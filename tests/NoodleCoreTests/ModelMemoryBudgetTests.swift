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

    @Test func refusalGivesTheReasonAndASmallerModel() {
        let others = [model(3_000_000_000, id: "small"), model(5_000_000_000, id: "mid"), model(9_000_000_000, id: "large")]
        let text = ModelMemoryBudget.refusal(name: "Big", need: ModelMemoryBudget.need(modelBytes: 7_000_000_000),
                                             totalMemory: mac, containerBytes: 3 * gib, alternatives: others)
        #expect(text == "Big needs about 8.6 GB of memory; this Mac can give models and containers 11.0 GB and running containers use 3.2 GB. It fits if you stop containers. mid (mid) fits now.")
        #expect(ModelMemoryBudget.refusal(name: "Huge", need: 16_000_000_000, totalMemory: mac, containerBytes: 0)
            .hasSuffix("so it is too big for this Mac."))
    }
}
