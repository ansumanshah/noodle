import Foundation
import Testing
@testable import NoodleModels

@Suite struct ModelMemoryGuardTests {
    private let quiet = Date(timeIntervalSince1970: 1_000_000 - 60)
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let warning = ModelMemoryWatchdog.warning
    private let critical = ModelMemoryWatchdog.critical
    private let growth = ModelMemoryGuard.swapGrowthLimit + 1

    private func unload(level: Int32 = 1, swap: UInt64 = 0, pinned: Bool = false, busy: Bool = false) -> Bool {
        ModelMemoryGuard.shouldUnload(level: level, swapUsed: swap, baselineSwap: 0, pinned: pinned, busy: { busy })
    }

    @Test func pinSurvivesIdleTimeout() throws {
        let root = scratchPath("pin")
        defer { try? FileManager.default.removeItem(at: root) }
        let keepAlive = try LocalModelKeepAlive("30s")
        #expect(try ModelPinSetting.idleEvictSeconds(keepAlive, pinned: false) == 30)
        try ModelPinSetting.set("qwen", pinned: true, root: root)
        #expect(ModelPinSetting.isPinned("qwen", root: root))
        #expect(try ModelPinSetting.idleEvictSeconds(keepAlive, pinned: ModelPinSetting.isPinned("qwen", root: root)) == nil)
        // A pinned model is never "may not be loaded" after any idle time.
        #expect(ModelMemoryWatchdog.mayBeLoaded(lastActivity: quiet, idleSeconds: nil, now: now))
        try ModelPinSetting.set("qwen", pinned: false, root: root)
        #expect(!ModelPinSetting.isPinned("qwen", root: root))
    }

    @Test func idleModelUnloadsOnSwapGrowthOrCriticalOnly() {
        #expect(!unload(level: 1))
        #expect(!unload(level: warning))
        #expect(unload(level: 1, swap: growth))
        #expect(!unload(level: 1, swap: ModelMemoryGuard.swapGrowthLimit))
        #expect(unload(level: critical))
    }

    /// Loading a multi-GB model swaps on a 16 GB Mac. Counting that as pressure unloaded it before the first request.
    @Test func swapFromTheLoadItselfDoesNotUnload() {
        var baseline = ModelMemoryGuard.SwapBaseline(swap: 0, now: now)   // taken before the load
        func unloads(at seconds: TimeInterval, swap: UInt64, log: String = "") -> Bool {
            baseline.update(swapUsed: swap, newLog: log, now: now.addingTimeInterval(seconds))
            return ModelMemoryGuard.shouldUnload(level: 1, swapUsed: swap, baselineSwap: baseline.swap, pinned: false, busy: { false })
        }
        #expect(!unloads(at: 1, swap: growth, log: "[llama] opening engine: m.gguf\n"))
        #expect(!unloads(at: 20, swap: 3 * growth))                        // a silent stretch of the load
        #expect(!unloads(at: 25, swap: 3 * growth, log: "[registry] model id=m ready\n"))
        #expect(!unloads(at: 90, swap: 3 * growth))                        // idle, nothing new
        #expect(unloads(at: 120, swap: 4 * growth))                        // idle and other apps push into swap
    }

    /// The server logs every pressure change by itself; that must not keep moving the baseline.
    @Test func pressureLinesDoNotHideSwapGrowth() {
        var baseline = ModelMemoryGuard.SwapBaseline(swap: 0, now: now)
        for second in stride(from: 40.0, through: 100, by: 10) {
            baseline.update(swapUsed: growth, newLog: "[hot-cache] memory pressure worse: warning\n", now: now.addingTimeInterval(second))
        }
        #expect(baseline.swap == 0)
    }

    @Test func neverUnloadsMidRequest() {
        #expect(!unload(level: critical, swap: growth, busy: true))
        #expect(!unload(level: critical, pinned: true, busy: true))
    }

    @Test func busyProbeOnlyRunsWhenMemoryIsShort() {
        var asked = 0
        _ = ModelMemoryGuard.shouldUnload(level: warning, swapUsed: 0, baselineSwap: 0, pinned: false) { asked += 1; return false }
        #expect(asked == 0)
    }

    @Test func pinnedIsExemptUntilCritical() {
        #expect(!unload(level: warning, pinned: true))
        #expect(!unload(level: 1, swap: 10 << 30, pinned: true))
        #expect(unload(level: critical, pinned: true))
    }

    @Test func metricsGaugesDecideIdle() {
        func body(_ running: Int, _ waiting: Int) -> Data {
            Data(#"{"counters":{},"gauges":{"requests_running":\#(running),"requests_waiting":\#(waiting)}}"#.utf8)
        }
        #expect(ModelMemoryGuard.isIdle(metrics: body(0, 0)))
        #expect(!ModelMemoryGuard.isIdle(metrics: body(1, 0)))
        #expect(!ModelMemoryGuard.isIdle(metrics: body(0, 2)))
        #expect(!ModelMemoryGuard.isIdle(metrics: Data("{}".utf8)))
        #expect(!ModelMemoryGuard.isIdle(metrics: Data("not json".utf8)))
    }

    @Test func statusWording() {
        #expect(ModelMemoryGuard.message == "Unloaded to free memory; it reloads on the next message")
    }
}
