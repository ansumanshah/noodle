import Foundation
import Testing
@testable import NoodleModels

@Suite struct ModelSplashTests {
    private func launch(_ splash: Bool) -> [String] {
        MLXServeLaunch.arguments(executable: "x", modelDirectories: [], endpoint: (host: "127.0.0.1", port: 1), idleEvictSeconds: nil,
                                 physicalMemory: 64 << 30, splash: splash)
    }

    @Test func staysOffUntilTurnedOn() throws {
        let root = scratchPath("splash")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!ModelSplash.enabled(root: root))
        try ModelSplash.set(true, root: root)
        #expect(ModelSplash.enabled(root: root))
        try ModelSplash.set(false, root: root)
        #expect(!ModelSplash.enabled(root: root))
        #expect(launch(false).contains("--no-splash"))
        #expect(!launch(true).contains("--no-splash"))
    }

    @Test(arguments: [
        ("Apple M4 Max", 64, 27, 3, true), ("Apple M3", 32, 26, 4, true), ("Apple M4", 16, 27, 3, false),
        ("Apple M2 Ultra", 192, 27, 3, false), ("Apple M1 Max", 64, 27, 3, false), ("Apple M5", 32, 26, 3, false),
    ])
    func onlyMacsThatCanRunIt(chip: String, gigabytes: UInt64, major: Int, minor: Int, runs: Bool) {
        let system = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
        #expect(ModelSplash.Mac(memory: gigabytes << 30, chip: chip, system: system).runsSplash == runs)
    }

    @Test func picksTheCompanionFromTheModelsOwnConfig() throws {
        let folder = scratchPath("splash-model")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func companion(_ json: String) throws -> ModelSplash.Companion? {
            try Data(json.utf8).write(to: folder.appendingPathComponent("config.json"))
            return ModelSplash.companion(forModelAt: folder)
        }
        let qwen4 = #""model_type":"qwen4_moe_text","hidden_size":2048,"num_hidden_layers":40,"num_experts":256,"vocab_size":248320"#
        #expect(try companion(#"{"model_type":"qwen4_moe","text_config":{\#(qwen4)}}"#) == ModelSplash.qwen4)
        #expect(try companion(#"{"model_type":"qwen3_5","hidden_size":5120,"num_hidden_layers":64,"vocab_size":248320}"#) == ModelSplash.qwen38)
        #expect(try companion(#"{"model_type":"muse_glimmer","hidden_size":6656,"num_hidden_layers":52,"vocab_size":202048}"#) == ModelSplash.museGlimmer)
        // A Sushi pack, a small Qwen and a broken file.
        #expect(try companion(#"{"expert_quant":{},\#(qwen4)}"#) == nil)
        #expect(try companion(#"{"model_type":"qwen3_5","hidden_size":2560,"num_hidden_layers":32,"vocab_size":248320}"#) == nil)
        #expect(try companion("{") == nil)
    }

    @Test func linksADownloadedCompanionWhereTheServerLooksAndDropsItAfter() throws {
        let models = scratchPath("splash-link"), weights = models.appendingPathComponent("weights")
        defer { try? FileManager.default.removeItem(at: models) }
        let link = MLXServeLaunch.home(in: models).appendingPathComponent(".mlx-serve/drafters/incoai/Qwen4-35B-A3B-DFlash2")
        let folder = ModelSplash.folder(ModelSplash.qwen4, weights: weights)
        func target() -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) }
        try ModelSplash.link(weights: weights, models: models)
        #expect(target() == nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for _ in 0..<2 { try ModelSplash.link(weights: weights, models: models); #expect(target() == folder.path) }
        try FileManager.default.removeItem(at: folder)
        try ModelSplash.link(weights: weights, models: models)
        #expect(target() == nil)
    }
}
