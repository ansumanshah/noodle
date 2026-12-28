import Foundation
import NoodleModels
import Testing
@testable import NoodleCLI

/// The gate behind `pull` (no containers counted) and `serve` (containers counted).
@Suite struct ModelBudgetGateTests {
    private func model(_ bytes: UInt64) -> LocalModel {
        LocalModel(id: "m", name: "M", bytes: bytes, installed: false, downloadable: true)
    }

    @Test func pullRefusesOnlyWhatIsTooBigAndServeAlsoCountsContainers() throws {
        let store = ModelStore(directory: try scratchDir("budget"))
        #expect(throws: (any Error).self) { try store.requireBudget(model(1 << 50), containerBytes: 0) }
        try store.requireBudget(model(1_000_000), containerBytes: 0)
        #expect(throws: (any Error).self) { try store.requireBudget(model(1_000_000), containerBytes: 1 << 50) }
    }

    @Test func aCacheAloneNeverRefusesAModelWhoseWeightsFit() throws {
        let store = ModelStore(directory: try scratchDir("budget"))
        let budget = ModelMemoryBudget.bytes(totalMemory: ProcessInfo.processInfo.physicalMemory)
        var model = model(1_000_000)
        // The full context alone takes the whole budget.
        model.contextCost = ModelContextCost(bytesPerToken: budget / 32768, window: 32768)
        try store.requireBudget(model, containerBytes: 0)
        try store.requireBudget(model, containerBytes: 0, keeping: 32768)
        #expect(throws: (any Error).self) { try store.requireBudget(model, containerBytes: budget) }
    }

    @Test func minContextIsTakenOutOfTheServeOptions() throws {
        let (rest, chosen) = try modelMinContextOption(["--port", "2000", "--min-context", "16384"])
        #expect(rest == ["--port", "2000"] && chosen == 16384)
        for bad in [["--min-context"], ["--min-context", "x"], ["--min-context", "0"], ["--min-context", "1", "--min-context", "2"]] {
            #expect(throws: (any Error).self) { try modelMinContextOption(bad) }
        }
    }
}
