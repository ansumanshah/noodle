import Foundation
import Testing
@testable import NoodleCLI
import NoodleModels

/// Fixture folders shaped like LM Studio, Ollama and the Hugging Face cache, with tiny fake weights.
@Suite struct ExternalModelTests {
    private struct Mac {
        let home: URL
        var store: ModelStore

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("external-\(UUID().uuidString)", isDirectory: true)
            home = root.appendingPathComponent("home", isDirectory: true).resolvingSymlinksInPath()
            store = ModelStore(directory: root.appendingPathComponent("noodle", isDirectory: true))
            store.environment = ["HOME": home.path]
        }

        @discardableResult func write(_ path: String, _ data: Data) throws -> URL {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        }

        func gguf(_ arch: String, _ tail: String = "", extraKey: String? = nil) -> Data {
            func number(_ value: UInt64, _ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
            func string(_ text: String) -> Data { number(UInt64(text.utf8.count), 8) + Data(text.utf8) }
            var data = Data("GGUF".utf8) + number(3, 4) + number(0, 8) + number(extraKey == nil ? 1 : 2, 8)
            data += string("general.architecture") + number(8, 4) + string(arch)
            if let extraKey { data += string(extraKey) + number(4, 4) + number(1, 4) }
            return data + Data(tail.utf8)
        }

        func ollama(_ name: String, tag: String = "latest", weights: Data, digest: Character, size: Int? = nil) throws {
            let hex = String(repeating: digest, count: 64)
            try write(".ollama/models/blobs/sha256-\(hex)", weights)
            let layer = #"{"mediaType":"application/vnd.ollama.image.model","digest":"sha256:\#(hex)","size":\#(size ?? weights.count)}"#
            try write(".ollama/models/manifests/registry.ollama.ai/library/\(name)/\(tag)", Data(#"{"layers":[\#(layer)]}"#.utf8))
        }

        func safetensors(_ format: String?, _ tensor: UInt8 = 0) -> Data {
            let meta = format.map { #""__metadata__":{"format":"\#($0)"},"# } ?? ""
            let header = Data(#"{\#(meta)"w":{"dtype":"F32","shape":[1],"data_offsets":[0,4]}}"#.utf8)
            return Data((0..<8).map { UInt8(truncatingIfNeeded: header.count >> (8 * $0)) }) + header + Data(repeating: tensor, count: 4)
        }

        func folder(_ path: String, format: String?, config: String = #"{"model_type":"qwen3"}"#) throws {
            try write(path + "/config.json", Data(config.utf8))
            try write(path + "/tokenizer.json", Data("{}".utf8))
            try write(path + "/model.safetensors", safetensors(format))
        }

        func listed(catalog: Bool = true) -> [String: LocalModel] {
            Dictionary(uniqueKeysWithValues: store.list(includeCatalog: catalog).filter { $0.source != nil }.map { ($0.id, $0) })
        }
    }

    @Test func ollamaModelsAreReadFromTheirManifestsAndBrokenOnesSkipped() throws {
        let mac = try Mac()
        try mac.ollama("tiny", weights: mac.gguf("llama", "a"), digest: "a")
        try mac.ollama("half", weights: mac.gguf("llama", "b"), digest: "b", size: 9_999)
        try mac.write(".ollama/models/manifests/registry.ollama.ai/library/broken/latest", Data("{not json".utf8))
        try mac.ollama("embed", weights: mac.gguf("nomic-bert", "e"), digest: "e")
        let found = mac.listed()
        #expect(found.keys.sorted() == ["ollama-embed-latest", "ollama-tiny-latest"])
        let tiny = try #require(found["ollama-tiny-latest"])
        #expect(tiny.name == "tiny:latest" && tiny.source == "Ollama" && tiny.installed && tiny.backend == .llamaCPP)
        #expect(tiny.location?.hasSuffix("blobs/sha256-" + String(repeating: "a", count: 64)) == true)
        #expect(found["ollama-embed-latest"]?.kind == .embeddings)
        // Served from where it is, and never removable.
        #expect(try mac.store.path(for: tiny.id).path == tiny.location)
        #expect(try mac.store.backend(for: tiny.id) == .llamaCPP)
        try mac.store.checkWeights(try mac.store.path(for: tiny.id))
        #expect(throws: CLIError.self) { try mac.store.remove(tiny.id) }
    }

    @Test func modelsTheEnginesCannotReadSayWhyAndStayOutOfTheInstalledList() throws {
        let mac = try Mac()
        try mac.ollama("oss", weights: mac.gguf("gptoss"), digest: "c")
        try mac.ollama("eyes", weights: mac.gguf("gemma3", extraKey: "gemma3.vision.block_count"), digest: "d")
        try mac.folder(".lmstudio/models/acme/awq", format: "pt",
                       config: #"{"model_type":"qwen3","quantization_config":{"quant_method":"awq"}}"#)
        let found = mac.listed()
        #expect(found["ollama-oss-latest"]?.unsupported?.contains("gptoss") == true)
        #expect(found["ollama-eyes-latest"]?.unsupported?.contains("vision") == true)
        #expect(found["lmstudio-acme-awq"]?.unsupported?.contains("AWQ") == true)
        #expect(found.values.allSatisfy { !$0.installed })
        #expect(mac.listed(catalog: false).isEmpty)
        #expect(throws: CLIError.self) { try mac.store.checkWeights(try mac.store.path(for: "ollama-oss-latest")) }
    }

    @Test func lmStudioFollowsItsSettingsFileAndTheHubCacheListsMLXAndGGUF() throws {
        let mac = try Mac()
        try mac.write(".lmstudio/settings.json", Data(#"{"downloadsFolder":"\#(mac.home.path)/picked"}"#.utf8))
        try mac.folder("picked/acme/tiny-mlx", format: "mlx")
        try mac.folder(".lmstudio/models/acme/ignored", format: "mlx")
        try mac.write(".cache/huggingface/hub/models--org--tiny/snapshots/abc/tiny-q4.gguf", mac.gguf("llama", "hub"))
        let found = mac.listed()
        #expect(found.keys.sorted() == ["hf-org-tiny-tiny-q4", "lmstudio-acme-tiny-mlx"])
        #expect(found["lmstudio-acme-tiny-mlx"]?.backend == .mlx)
        #expect(found["hf-org-tiny-tiny-q4"]?.source == "Hugging Face cache")
    }

    @Test func oneSetOfWeightsIsListedOnceAndNoodlesCopyWins() throws {
        let mac = try Mac()
        let shared = mac.gguf("llama", "same")
        try mac.ollama("copy", weights: shared, digest: "f")
        try mac.write(".lmstudio/models/acme/copy/copy.gguf", shared)
        #expect(mac.listed().keys.sorted() == ["lmstudio-acme-copy-copy"])
        try FileManager.default.createDirectory(at: mac.store.weights, withIntermediateDirectories: true)
        try shared.write(to: mac.store.weights.appendingPathComponent("mine.gguf"))
        #expect(mac.listed().isEmpty)
    }

    @Test func aModelFolderChosenInsideAnotherAppNeverDeletesItsFiles() throws {
        var mac = try Mac()
        let file = try mac.write(".lmstudio/models/acme/x/x.gguf", mac.gguf("llama", "lm"))
        try mac.ollama("tiny", weights: mac.gguf("llama", "ol"), digest: "a")
        for (folder, id) in [(".lmstudio/models", "lmstudio-acme-x-x"), (".ollama", "ollama-tiny-latest")] {
            mac.store.customWeights = mac.home.appendingPathComponent(folder, isDirectory: true)
            let weights = try mac.store.path(for: id)
            #expect(try mac.store.backend(for: id) == .llamaCPP)
            try mac.store.checkWeights(weights)
            #expect(throws: CLIError.self) { try mac.store.remove(id) }
            #expect(FileManager.default.fileExists(atPath: weights.path))
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func fineTunesWithTheSameHeaderAreBothListed() throws {
        let mac = try Mac()
        try mac.folder(".lmstudio/models/acme/base", format: "mlx")
        try mac.folder(".lmstudio/models/acme/tuned", format: "mlx")
        try mac.write(".lmstudio/models/acme/tuned/model.safetensors", mac.safetensors("mlx", 1))
        #expect(mac.listed().keys.sorted() == ["lmstudio-acme-base", "lmstudio-acme-tuned"])
    }

    @Test func aGGUFBesidePyTorchWeightsIsTheOneListed() throws {
        let mac = try Mac()
        try mac.folder(".lmstudio/models/acme/mixed", format: "pt")
        try mac.write(".lmstudio/models/acme/mixed/m.gguf", mac.gguf("llama", "m"))
        let found = mac.listed()
        #expect(found.keys.sorted() == ["lmstudio-acme-mixed-m"])
        #expect(found["lmstudio-acme-mixed-m"]?.installed == true)
    }

    @Test func aMacWithoutTheseAppsListsNothing() throws {
        #expect(try Mac().listed().isEmpty)
    }
}
