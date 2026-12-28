import Foundation
import NoodleCore

extension Engine {
    private static let restoreAttempts = 8

    /// A bind folder of this container may be back after a move: mount again what Linux dropped inside it meanwhile.
    /// One loop per container; a call during it starts its attempts over. The container's lock is held for one attempt at
    /// a time, so removing or restarting the container does not wait for the rest.
    func restoreMounts(_ id: String) async {
        let running = restoringMounts[id] != nil
        restoringMounts[id] = Self.restoreAttempts
        guard !running else { return }
        defer { restoringMounts[id] = nil }
        while let left = restoringMounts[id], left > 0 {
            restoringMounts[id] = left - 1
            let done = (try? await withLock(id) { await restoreMountsOnce(id, last: left == 1) }) ?? true
            if done, restoringMounts[id] == left - 1 { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// False when it is worth another try: a folder is still away, or the Mac has not caught up with the move yet.
    private func restoreMountsOnce(_ id: String, last: Bool) async -> Bool {
        guard let c = containers[id], c.isRunningLike else { return true }
        do {
            let reply = try await runtime(for: c).guest.call(GuestOp.mountsRestore, ["container": .string(id)], boot: false)
            let missing = reply["unreachable"]?.int ?? 0
            if missing > 0, last { log.error("\(missing) mounts inside a moved folder are not back in \(id.prefix(12), privacy: .public)") }
            return missing == 0
        } catch {
            if last { log.error("restore mounts in \(id.prefix(12), privacy: .public): \(String(describing: error), privacy: .public)") }
            return false
        }
    }
}
