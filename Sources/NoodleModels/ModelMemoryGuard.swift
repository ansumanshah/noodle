import Foundation

/// Decides whether to unload an idle mlx-serve model before the Mac starts swapping. Pure: the caller passes the
/// pressure level, swap and an in-flight probe, so tests need no real pressure or clock.
public enum ModelMemoryGuard {
    public static let swapGrowthLimit: UInt64 = 512 << 20
    public static let unloadGrowthLimit: UInt64 = 1 << 30
    public static let unloadIdleLimit: UInt64 = 2 << 30
    public static let message = "Unloaded to free memory; it reloads on the next message"
    public static let restartedAfterUnloadMessage = "restarted to release memory after unload"

    /// Whether an mlx-serve server kept resident weights after unloading a model:
    /// more than 1 GiB above its footprint before that model loaded, or above 2 GiB with no model loaded.
    public static func shouldRestartAfterUnload(
        footprintAfter: UInt64?,
        footprintBeforeLoad: UInt64?,
        otherModelLoaded: Bool
    ) -> Bool {
        guard !otherModelLoaded, let footprintAfter else { return false }
        if let footprintBeforeLoad, footprintAfter > footprintBeforeLoad,
           footprintAfter - footprintBeforeLoad > unloadGrowthLimit {
            return true
        }
        return footprintAfter > unloadIdleLimit
    }

    /// The swap level that growth is measured from. A load or a request writes the runtime log, so the baseline
    /// follows swap until `settle` after the last such write: that growth is the model's own, not another app's.
    public struct SwapBaseline: Sendable {
        public static let settle: TimeInterval = 30
        public private(set) var swap: UInt64
        private var lastActivity: Date

        /// Starting counts as activity: a load is what comes next.
        public init(swap: UInt64, now: Date) { self.swap = swap; lastActivity = now }

        public mutating func update(swapUsed: UInt64, newLog: String, now: Date) {
            // mlx-serve logs `[hot-cache]` on every memory pressure change, loaded or idle. Counting those as
            // activity would hold the baseline up exactly while another app is pushing the Mac into swap.
            if newLog.split(separator: "\n").contains(where: { !$0.hasPrefix("[hot-cache]") }) { lastActivity = now }
            if now.timeIntervalSince(lastActivity) < Self.settle { swap = swapUsed }
        }
    }

    /// Unpinned: when swap grew over 512 MB since the model went quiet, or pressure is critical. Pinned: only at critical.
    /// Warning pressure alone is common on 16 GB and would unload after every reply, so it does not count.
    /// `busy` is only asked once the memory test passes, and it must answer true when the runtime cannot say.
    public static func shouldUnload(level: Int32, swapUsed: UInt64, baselineSwap: UInt64, pinned: Bool,
                                    busy: () -> Bool) -> Bool {
        let critical = level >= ModelMemoryWatchdog.critical
        let swapping = !pinned && swapUsed > baselineSwap &+ swapGrowthLimit
        return (critical || swapping) && !busy()
    }

    /// Whether a `/metrics.json` body shows no running or waiting request. Anything unreadable counts as busy.
    public static func isIdle(metrics: Data) -> Bool {
        struct Metrics: Decodable {
            struct Gauges: Decodable { let requests_running: Double?, requests_waiting: Double? }
            let gauges: Gauges
        }
        guard let gauges = (try? JSONDecoder().decode(Metrics.self, from: metrics))?.gauges,
              let running = gauges.requests_running, let waiting = gauges.requests_waiting else { return false }
        return running == 0 && waiting == 0
    }
}
