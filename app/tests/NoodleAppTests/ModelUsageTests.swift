import Foundation
import SwiftUI
import Testing
@testable import NoodleApp
import NoodleCore
import NoodleModels

@Suite struct ModelUsageTests {
    @Test func contextShowsUsedOfWindowAndWarnsNearFullOrWhenAnAgentWouldNotFit() throws {
        let row = try #require(ModelUsage.context(used: 18_000, limit: 32_768))
        #expect(row.value == "18k of 32k" && row.level == .normal)
        #expect(ModelUsage.context(used: 27_000, limit: 32_768)?.level == .warning)
        let full = try #require(ModelUsage.context(used: 40_000, limit: 32_768))
        #expect(full.level == .critical && full.fraction == 1)
        // Inkling at 16K with Claude Code set up: its first prompt alone overflows.
        #expect(ModelUsage.context(used: 0, limit: 16_384, agentPrompt: ModelUsage.agentPrompt([.claudeCode]))?.level == .warning)
        #expect(ModelUsage.context(used: 0, limit: 32_768, agentPrompt: ModelUsage.agentPrompt([.claudeCode, .codex]))?.level == .normal)
        #expect(ModelUsage.context(used: 500, limit: nil) == nil)
        #expect(ModelUsage.agentPrompt([]) == nil)
    }

    @Test func speedUsesServerRatesAndNeverTheWholeRequestAverage() {
        let llama = ModelGenerationMetrics(timeToFirstToken: 1.2, elapsed: 9, outputTokens: 217,
                                           serverPromptPerSecond: 210.4, serverDecodePerSecond: 31.2)
        #expect(ModelUsage.speed(llama) == "1.2 s · 210 in · 31 out tok/s")
        // mlx-serve: no prompt rate, so it is left out; writing speed counts only time after the first token.
        let mlx = ModelGenerationMetrics(timeToFirstToken: 1, elapsed: 5, outputTokens: 200)
        #expect(ModelUsage.speed(mlx) == "1.0 s · 50 out tok/s")
        #expect(ModelUsage.speed(ModelGenerationMetrics(elapsed: 3)) == nil)
        #expect(ModelUsage.speed(nil) == nil)
    }

    @Test func writingSpeedExcludesToolRoundsAndNeedsAFifthOfASecond() {
        // Two rounds wrote 300 tokens in 6 s of writing; the tool run and the second prompt read are not in decodeSeconds.
        let rounds = ModelGenerationMetrics(timeToFirstToken: 1, elapsed: 20, outputTokens: 320, decodeTokens: 300, decodeSeconds: 6)
        #expect(rounds.decodeTokensPerSecond == 50)
        #expect(ModelGenerationMetrics(timeToFirstToken: 1, elapsed: 1.1, outputTokens: 3).decodeTokensPerSecond == nil)
        #expect(ModelGenerationMetrics(elapsed: 5, outputTokens: 30, decodeTokens: 30, decodeSeconds: 0.1).decodeTokensPerSecond == nil)
    }

    @Test func contextUsesOneUnitForUsedAndWindow() {
        // 32,700 of a 32,768 window is under the window in 1,024s; in 1,000s it read "33k of 32k".
        #expect(ModelGenerationMetrics.contextText(used: 32_700, limit: 32_768) == "32k of 32k")
        #expect(ModelUsage.context(used: 32_768, limit: 32_768)?.level == .critical)
        #expect(ModelGenerationMetrics.contextText(used: 3_300, limit: 32_000) == "3.3k of 32k")
    }

    @Test func memoryReadingsPublishOnlyOnRealChangeAndStatusEqualityIgnoresThem() {
        #expect(!ModelUsage.residentChanged(4 << 30, (4 << 30) + (10 << 20)))
        #expect(ModelUsage.residentChanged(4 << 30, (4 << 30) + (64 << 20)))
        #expect(ModelUsage.residentChanged(nil, 1) && ModelUsage.residentChanged(1, nil) && !ModelUsage.residentChanged(nil, nil))
        #expect(LocalModelStatus(phase: .ready, model: "m", residentBytes: 1) == LocalModelStatus(phase: .ready, model: "m", residentBytes: 2))
        #expect(LocalModelStatus(phase: .ready, contextTokens: 8192) != LocalModelStatus(phase: .ready, contextTokens: 16384))
    }

    @Test func gpuRowOnlyForLlamaCppLaunches() {
        #expect(ModelUsage.gpu(cpuMoELayers: 12, expertLayers: 40)?.value == "28 of 40 layers on GPU")
        // 16 GB passes 99 to cover every layer.
        #expect(ModelUsage.gpu(cpuMoELayers: 99, expertLayers: 40)?.value == "0 of 40 layers on GPU")
        #expect(ModelUsage.gpu(cpuMoELayers: nil, expertLayers: nil) == nil)
        #expect(ModelUsage.gpu(cpuMoELayers: 4, expertLayers: 0) == nil)
    }

    @Test func gpuNoteCountsDownAsMemoryIsFreed() {
        #expect(ModelUsage.gpuShortfall(need: 12 << 30, available: 9 << 30) == 3 << 30)
        #expect(ModelUsage.gpuShortfall(need: 12 << 30, available: 13 << 30) == 0)
        #expect(ModelUsage.gpuShortfall(need: nil, available: 13 << 30) == nil && ModelUsage.gpuShortfall(need: 12 << 30, available: nil) == nil)
    }

    @Test func cacheSaysWhatWasReusedAndStaysAwayWhenTheServerIsSilent() {
        let llama = ModelGenerationMetrics(timeToFirstToken: 1, elapsed: 5, cachedTokens: 2_600, promptTokens: 3_100, serverPromptPerSecond: 500)
        let hit = ModelUsage.cache(llama, diskBytes: nil)
        #expect(hit?.reused?.value == "2.6k of 3.1k reused" && hit?.saved == "Saved about 5.2 s" && hit?.disk == nil)
        #expect(abs((hit?.reused?.fraction ?? 0) - 0.839) < 0.001)
        // mlx-serve measures no reading speed, so no time is claimed.
        let mlx = ModelUsage.cache(ModelGenerationMetrics(timeToFirstToken: 8, elapsed: 9, cachedTokens: 4_000, promptTokens: 3_100), diskBytes: 3 << 29)
        #expect(mlx?.reused?.fraction == 1 && mlx?.reused?.value == "3.1k of 3.1k reused")
        #expect(mlx?.saved == nil && mlx?.disk == "1.5 GB on disk for all models")
        #expect(ModelUsage.cache(ModelGenerationMetrics(elapsed: 5, cachedTokens: 0, promptTokens: 900), diskBytes: nil)
                == .init(reused: .init(value: "Nothing reused", fraction: 0)))
        #expect(ModelUsage.cache(ModelGenerationMetrics(elapsed: 5, promptTokens: 900), diskBytes: 0) == nil)
        #expect(ModelUsage.cache(nil, diskBytes: 3 << 29) == .init(disk: "1.5 GB on disk for all models"))
    }

    /// The runtime's folder starts with a dot, so the walk must not skip hidden folders.
    @Test func cacheSizeCountsTheRuntimesHiddenFolder() throws {
        let models = testFolder.appendingPathComponent("noodle-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: models) }
        let folder = MLXServeLaunch.cacheDirectory(in: models).appendingPathComponent("model/e1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100_000).write(to: folder.appendingPathComponent("c0.safetensors"))
        #expect(StorageUsage.allocatedBytes(of: MLXServeLaunch.cacheDirectory(in: models)) >= 100_000)
    }

    @Test func memoryTurnsAmberThenRedOnTheWatchdogsRule() {
        var m = ModelUsage.Memory(total: 16 << 30, model: 4 << 30, vm: 2 << 30, pressure: 1, swapGrowth: 0)
        #expect(m.level == .normal && m.share(m.model) == 0.25 && m.text == "4 GB model · 2 GB VM")
        #expect(ModelUsage.Memory(total: 16 << 30, model: 4 << 30, vm: 0, pressure: 1, swapGrowth: 0).text == "4 GB model")
        m.swapGrowth = 200 << 20
        #expect(m.level == .warning)
        m.swapGrowth = 0; m.pressure = ModelMemoryWatchdog.warning
        #expect(m.level == .warning)
        m.swapGrowth = ModelMemoryWatchdog.swapGrowthLimit + 1
        #expect(m.level == .critical)
        m.swapGrowth = 0; m.pressure = ModelMemoryWatchdog.critical
        #expect(m.level == .critical)
    }
}

extension RenderTests {
    @MainActor @Suite struct ModelUsageRenderTests {
        /// The panel from the demo store and demo Mac figures, Context, Speed, GPU and Memory. PNG in `app/.build/render/`.
        @Test func usagePanelShowsEveryRow() async {
            let store = ModelsPageStore(demo: true, demoState: .running)
            store.generationMetrics = ModelGenerationMetrics(timeToFirstToken: 1.2, elapsed: 8.2, outputTokens: 217, cachedTokens: 15_000, promptTokens: 18_000,
                                                             contextTokens: 18_217, serverPromptPerSecond: 210, serverDecodePerSecond: 31)
            let usage = ModelUsage.make(store: store, sample: .demo, agents: [.claudeCode], cacheBytes: 3 << 29)
            #expect(usage.cache?.reused != nil && usage.cache?.saved != nil && usage.cache?.disk != nil)
            #expect(usage.context != nil && usage.speed != nil && usage.gpu != nil && usage.memory != nil)
            let view = ModelUsagePanel(usage: usage, freeMemory: { "" }).buttonStyle(.neutralAction)
            let r = await RenderHarness.render(view, name: "models-usage-panel", size: CGSize(width: 260, height: 240),
                                               compositeAppKitControls: false)
            #expect(r.inkRatio > 0.02, "usage panel rendered blank: \(r.png.path)")
        }
    }
}
