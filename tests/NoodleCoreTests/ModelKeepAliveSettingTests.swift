import Foundation
import Testing
@testable import NoodleModels

@Suite struct ModelParallelSettingTests {
    @Test func savesResetsAndRefusesInvalid() throws {
        let root = scratchPath("parallel")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ModelParallelSetting.saved(root: root) == nil)
        try ModelParallelSetting.set(8, root: root)
        #expect(ModelParallelSetting.saved(root: root) == 8)
        try ModelParallelSetting.set(nil, root: root)
        #expect(ModelParallelSetting.saved(root: root) == nil)
        for bad in ["0", "17", "-1", "x", ""] { #expect(throws: (any Error).self) { try ModelParallelSetting.parse(bad) } }
        #expect(throws: (any Error).self) { try ModelParallelSetting.set(0, root: root) }
        #expect(ModelParallelSetting.saved(root: root) == nil)
    }

    @Test func reachesBothEngines() throws {
        let llama = LlamaServer.arguments(executable: "x", model: (url: URL(fileURLWithPath: "/m.gguf"), alias: "a"),
                                          endpoint: (host: "127.0.0.1", port: 1), keyFile: URL(fileURLWithPath: "/k"), cpuMoELayers: 0, parallel: 6)
        #expect(llama.firstIndex(of: "-np").map { llama[$0 + 1] } == "6")
        #expect(llama.contains("--kv-unified"))
        let none = LlamaServer.arguments(executable: "x", model: (url: URL(fileURLWithPath: "/m.gguf"), alias: "a"),
                                          endpoint: (host: "127.0.0.1", port: 1), keyFile: URL(fileURLWithPath: "/k"), cpuMoELayers: 0)
        #expect(!none.contains("-np") && !none.contains("--kv-unified"))
        let mlx = MLXServeLaunch.arguments(executable: "x", modelDirectories: [], endpoint: (host: "127.0.0.1", port: 1),
                                           idleEvictSeconds: nil, physicalMemory: 16 << 30, parallel: 6)
        #expect(mlx.firstIndex(of: "--max-concurrent").map { mlx[$0 + 1] } == "6")
        let unset = MLXServeLaunch.arguments(executable: "x", modelDirectories: [], endpoint: (host: "127.0.0.1", port: 1),
                                             idleEvictSeconds: nil, physicalMemory: 16 << 30)
        #expect(!unset.contains("--max-concurrent"))
    }
}

@Suite struct ModelKeepAliveSettingTests {
    @Test func precedenceIsExplicitThenSavedThenDefault() throws {
        let root = scratchPath("keep-alive")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ModelKeepAliveSetting.effective(explicit: nil, root: root) == .default)
        try ModelKeepAliveSetting.set("1h", root: root)
        #expect(ModelKeepAliveSetting.effective(explicit: nil, root: root).seconds == 3600)
        #expect(ModelKeepAliveSetting.effective(explicit: try LocalModelKeepAlive("30s"), root: root).seconds == 30)
        try ModelKeepAliveSetting.set(nil, root: root)
        #expect(ModelKeepAliveSetting.effective(explicit: nil, root: root) == .default)
    }

    @Test func presetsRoundTripAndKeepLoadedNeverEvicts() throws {
        let root = scratchPath("keep-alive")
        defer { try? FileManager.default.removeItem(at: root) }
        for preset in ModelKeepAliveSetting.presets {
            try ModelKeepAliveSetting.set(preset.duration, root: root)
            #expect(ModelKeepAliveSetting.savedText(root: root) == preset.duration)
        }
        #expect(try ModelKeepAliveSetting.saved(root: root)?.idleEvictSeconds() == nil)
    }

    @Test func rejectsInvalidAndIgnoresCorruptFiles() throws {
        let root = scratchPath("keep-alive")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: CocoaError.self) { try ModelKeepAliveSetting.set("soon", root: root) }
        try FileManager.default.createDirectory(at: ModelKeepAliveSetting.file(root: root).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: ModelKeepAliveSetting.file(root: root))
        #expect(ModelKeepAliveSetting.saved(root: root) == nil)
    }
}
