import Testing
@testable import NoodleModels

@Suite struct ModelMemoryBudgetTests {
    private let gib: UInt64 = 1 << 30
    private var mac: UInt64 { 16 * gib }

    private func model(_ bytes: UInt64, resident: UInt64? = nil, id: String = "m", kind: LocalModelKind = .chat) -> LocalModel {
        LocalModel(id: id, name: id, bytes: bytes, installed: false, downloadable: true, kind: kind, residentBytes: resident)
    }

    @Test func budgetLeavesMacOSAndHeadroom() {
        #expect(ModelMemoryBudget.bytes(totalMemory: mac) == 11_000_000_000)
        #expect(ModelMemoryBudget.bytes(totalMemory: 8 * gib) == 3_000_000_000)
        #expect(ModelMemoryBudget.bytes(totalMemory: 4 * gib) == 3_000_000_000)
    }

    @Test func containersKeepWhatTheGuestUsesPlusHeadroom() {
        #expect(ModelMemoryBudget.containerBytes(running: 0, guestUsed: gib, vmFootprint: 2 * gib) == 0)
        #expect(ModelMemoryBudget.containerBytes(running: 1, guestUsed: gib, vmFootprint: 4 * gib) == gib + gib / 4 + 256 << 20)
        #expect(ModelMemoryBudget.containerBytes(running: 1, guestUsed: gib, vmFootprint: gib) == gib)
        #expect(ModelMemoryBudget.containerBytes(running: 1, guestUsed: 0, vmFootprint: nil) == 512 << 20)
        #expect(ModelMemoryBudget.containerBytes(running: 1, guestUsed: nil, vmFootprint: 2 * gib) == 2 * gib)
    }

    @Test func fitSaysWhetherContainersAreInTheWay() {
        let held = 3 * gib
        #expect(ModelMemoryBudget.fit(model(4_000_000_000), totalMemory: mac, containerBytes: held) == .fits)
        #expect(ModelMemoryBudget.fit(model(7_000_000_000), totalMemory: mac, containerBytes: held) == .fitsIfContainersStop)
        #expect(ModelMemoryBudget.fit(model(13_000_000_000), totalMemory: mac, containerBytes: 0) == .tooBig)
        #expect(ModelMemoryBudget.fit(model(4_000_000_000), totalMemory: mac, containerBytes: 40 * gib) == .fitsIfContainersStop)
        #expect(ModelMemoryBudget.fit(model(21_000_000_000, resident: 9_752_076_384), totalMemory: mac, containerBytes: held) == .fits)
        #expect(ModelMemoryBudget.fit(model(13_000_000_000, kind: .imageGeneration), totalMemory: mac, containerBytes: 0) == .fits)
    }

    /// Qwen 3 0.6B on llama.cpp at 16 GB: 60,928 bytes a token at q8_0, 32K tokens.
    private func small(window: Int = 32768) -> LocalModel {
        var small = model(396_705_472, id: "small")
        small.contextCost = ModelContextCost(bytesPerToken: 60_928, window: window)
        return small
    }

    @Test func aKnownCacheReplacesThePercentageAndIsNotAddedToIt() {
        // Measured 2.59 GB loaded; the weights alone said 0.96 GB.
        #expect(ModelMemoryBudget.plan(small(), free: 11_000_000_000)
            == .init(need: 396_705_472 + 500_000_000 + 60_928 * 32768, window: 32768, reduced: false))
        // A cache under 15% of the weights changes nothing.
        #expect(ModelMemoryBudget.need(modelBytes: 8_000_000_000, cacheBytes: 1_000_000_000) == ModelMemoryBudget.need(modelBytes: 8_000_000_000))
        #expect(ModelMemoryBudget.need(modelBytes: 8_000_000_000, cacheBytes: 2_000_000_000) == 10_500_000_000)
        #expect(ModelMemoryBudget.need(modelBytes: 1, cacheBytes: .max) == .max)
        #expect(ModelMemoryBudget.plan(model(4_000_000_000), free: 0) == .init(need: 5_100_000_000, window: nil, reduced: false))
    }

    @Test func aModelThatFitsOnlyWithASmallerContextStillFits() {
        let held: UInt64 = 9_000_000_000   // 2 GB left
        let plan = ModelMemoryBudget.plan(small(), free: ModelMemoryBudget.free(totalMemory: mac, containerBytes: held))
        #expect(plan.window == 16384 && plan.reduced && plan.need <= 2_000_000_000)
        #expect(ModelMemoryBudget.fit(small(), totalMemory: mac, containerBytes: held) == .fits)
        // A chosen context is kept, and does not refuse a model whose weights fit.
        let kept = ModelMemoryBudget.plan(small(), free: 2_000_000_000, keeping: 32768)
        #expect(kept.window == 32768 && !kept.reduced)
        #expect(ModelMemoryBudget.fit(small(), totalMemory: mac, containerBytes: held, keeping: 32768) == .fits)
        #expect(ModelMemoryBudget.fit(small(), totalMemory: mac, containerBytes: held, keeping: 16384) == .fits)
    }

    @Test func theCacheNeverMakesAModelTooBigThatFitsByItsWeights() {
        // Llama 3.2 3B on an 8 GB Mac: 2.82 GB by its weights, 3.02 GB with its cache, 3 GB to give.
        var llama = model(2_019_000_000)
        llama.contextCost = ModelContextCost(bytesPerToken: 60_928, window: 8192)
        #expect(ModelMemoryBudget.plan(llama, free: 3_000_000_000).window == 4096)
        #expect(ModelMemoryBudget.fit(llama, totalMemory: 8 * gib, containerBytes: 0, keeping: 5000) == .fits)
        // Beside containers, where even the smallest context is over.
        var eightBit = model(3_420_000_000)
        eightBit.contextCost = ModelContextCost(bytesPerToken: 458_752, window: 32768)
        let plan = ModelMemoryBudget.plan(eightBit, free: 5_000_000_000)
        #expect(plan.window == 4096 && plan.reduced && plan.need <= 5_000_000_000)
    }

    @Test func contextStepsHalveDownToTheSmallestAndNeverBelowTheChosenSize() {
        let cost = ModelContextCost(bytesPerToken: 1, window: 32768)
        #expect(cost.windows() == [32768, 16384, 8192, 4096])
        #expect(cost.windows(keeping: 10_000) == [32768, 16384])
        #expect(cost.windows(keeping: 1_000_000) == [32768])
        #expect(ModelContextCost.smaller(than: 4096) == nil)
        #expect(ModelContextCost(bytesPerToken: .max, window: 32768).bytes(window: 2) == .max)
    }

    @Test func refusalGivesTheReasonAndASmallerModel() {
        let others = [model(3_000_000_000, id: "small"), model(5_000_000_000, id: "mid"), model(9_000_000_000, id: "large")]
        let text = ModelMemoryBudget.refusal(name: "Big", need: ModelMemoryBudget.need(modelBytes: 7_000_000_000),
                                             totalMemory: mac, containerBytes: 3 * gib, alternatives: others)
        #expect(text == "Big needs about 8.6 GB of memory; this Mac can give models and containers 11.0 GB and running containers use 3.2 GB. It fits if you stop containers. mid (mid) fits now.")
        #expect(ModelMemoryBudget.refusal(name: "Huge", need: 16_000_000_000, totalMemory: mac, containerBytes: 0)
            .hasSuffix("so it is too big for this Mac."))
    }
}
