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
}
