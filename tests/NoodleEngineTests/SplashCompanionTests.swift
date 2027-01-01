import Foundation
import NoodleModels
import Testing
@testable import NoodleCLI

@Suite struct SplashCompanionTests {
    private let files = FileManager.default

    /// A store with one installed Qwen 4 in MLX form.
    private func store() throws -> ModelStore {
        let store = ModelStore(directory: try scratchDir("splash-companion"), customWeights: nil)
        let model = store.weights.appendingPathComponent("qwen4.mlx", isDirectory: true)
        try files.createDirectory(at: model, withIntermediateDirectories: true)
        let config = #"{"model_type":"qwen4_moe","hidden_size":2048,"num_hidden_layers":40,"num_experts":256,"vocab_size":248320}"#
        try Data(config.utf8).write(to: model.appendingPathComponent("config.json"))
        for name in ["tokenizer.json", "tokenizer_config.json", "model.safetensors"] {
            try Data("{}".utf8).write(to: model.appendingPathComponent(name))
        }
        return store
    }

    @Test func aStoppedDownloadIsNeverTakenForACompleteOne() throws {
        struct Stopped: Error {}
        let store = try store()
        defer { try? files.removeItem(at: store.directory) }
        #expect(throws: Stopped.self) {
            try store.pullSplashCompanion(for: "qwen4", fetch: { _, target, file, _ in
                guard file.name == "config.json" else { throw Stopped() }
                try Data("x".utf8).write(to: target)
            })
        }
        #expect(!ModelSplash.isInstalled(ModelSplash.qwen4, weights: store.weights))
        #expect(!files.fileExists(atPath: store.weights.appendingPathComponent(".splash/.partial").path))

        try store.pullSplashCompanion(for: "qwen4", fetch: { _, target, _, _ in try Data("x".utf8).write(to: target) })
        #expect(ModelSplash.isInstalled(ModelSplash.qwen4, weights: store.weights))
        try #require(store.list(includeCatalog: false).contains { $0.id == "qwen4" })
        try store.removeSplashCompanion(ModelSplash.qwen4)
        #expect(ModelSplash.isInstalled(ModelSplash.qwen4, weights: store.weights), "a model still uses it")
        try store.remove("qwen4")
        try store.removeSplashCompanion(ModelSplash.qwen4)
        #expect(!ModelSplash.isInstalled(ModelSplash.qwen4, weights: store.weights))
    }
}
