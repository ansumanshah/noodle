import Foundation
import Testing
@testable import NoodleCLI
import NoodleModels

@Suite struct ModelPackLayoutTests {
    private func store() throws -> (ModelStore, URL) {
        let root = try scratchDir("pack")
        return (ModelStore(directory: root), root)
    }

    /// Builds a pack folder from relative names; `config.json` defaults to a model_type of `type`.
    private func pack(_ root: URL, type: String, _ names: [String]) throws -> URL {
        let dir = root.appendingPathComponent("pack.mlx", isDirectory: true)
        for name in names + ["config.json"] {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((name == "config.json" ? #"{"model_type":"\#(type)"}"# : "{}").utf8).write(to: url)
        }
        return dir
    }

    @Test func chatEmbeddingAndSpeechToTextPacksPass() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        try store.checkMLX(try pack(root, type: "qwen3", ["tokenizer.json", "model.safetensors"]))
        try FileManager.default.removeItem(at: root.appendingPathComponent("pack.mlx"))
        // Qwen3-ASR has vocab.json and merges.txt instead of tokenizer.json.
        try store.checkMLX(try pack(root, type: "qwen3_asr", ["vocab.json", "merges.txt", "model.safetensors", "preprocessor_config.json"]))
    }

    @Test func kokoroPackNeedsItsVoicesAndAllowsG2PTables() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let names = ["model.safetensors", "voices.safetensors", "g2p/us_gold.json"]
        let dir = try pack(root, type: "kokoro", names)
        try store.checkMLX(dir)
        #expect(try store.mlxFiles(dir).map { store.mlxRelativePath($0, in: dir) }.contains("g2p/us_gold.json"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("voices.safetensors"))
        #expect(throws: CLIError.self) { try store.checkMLX(dir) }
    }

    @Test func packWithoutATokenizerIsRefused() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: CLIError.self) { try store.checkMLX(try pack(root, type: "qwen3", ["vocab.json", "model.safetensors"])) }
    }

    @Test func otherSubfoldersAndWrongFilesInsideAreIgnored() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let dir = try pack(root, type: "kokoro", ["model.safetensors", "voices.safetensors", "g2p/tool.py", "g2p/x.safetensors",
                                                   "extra/evil.json", "run.py", "weights.bin", "voices/af.pt"])
        let found = Set(try store.mlxFiles(dir).map { store.mlxRelativePath($0, in: dir) })
        #expect(found == ["config.json", "model.safetensors", "voices.safetensors"])
    }

    @Test func symlinksAreRefusedTopLevelAndInsideG2P() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.json")
        try Data("{}".utf8).write(to: outside)
        let dir = try pack(root, type: "kokoro", ["model.safetensors", "voices.safetensors", "g2p/ok.json"])
        let inner = dir.appendingPathComponent("g2p/link.json")
        try FileManager.default.createSymbolicLink(at: inner, withDestinationURL: outside)
        #expect(throws: CLIError.self) { try store.mlxFiles(dir) }
        try FileManager.default.removeItem(at: inner)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("tokenizer.json"), withDestinationURL: outside)
        #expect(throws: CLIError.self) { try store.mlxFiles(dir) }
    }

    @Test func symlinkedG2PFolderIsNotFollowed() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let dir = try pack(root, type: "kokoro", ["model.safetensors", "voices.safetensors"])
        let target = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: target.appendingPathComponent("a.json"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("g2p"), withDestinationURL: target)
        #expect(!(try store.mlxFiles(dir)).contains { $0.path.contains("g2p") })
    }

    @Test func importCopiesTheG2PFolder() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try pack(root, type: "kokoro", ["model.safetensors", "voices.safetensors", "g2p/us_gold.json"])
        try store.importWeights(source, as: "my-kokoro")
        let installed = try store.path(for: "my-kokoro")
        #expect(FileManager.default.fileExists(atPath: installed.appendingPathComponent("g2p/us_gold.json").path))
    }

    private let fluxNames = ["text_encoder/0.safetensors", "text_encoder/model.safetensors.index.json", "tokenizer/tokenizer.json",
                             "tokenizer/chat_template.jinja", "transformer/0.safetensors", "vae/0.safetensors"]

    @Test func fluxPackWithWeightsAndTokenizerInSubfoldersPasses() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let dir = try pack(root, type: "flux2-klein-4b", fluxNames)
        try store.checkMLX(dir)
        try store.importWeights(dir, as: "my-flux")
        let installed = try store.path(for: "my-flux")
        for name in fluxNames { #expect(FileManager.default.fileExists(atPath: installed.appendingPathComponent(name).path), "\(name)") }
    }

    @Test func fluxPackWithoutATokenizerIsRefused() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let dir = try pack(root, type: "flux2-klein-4b", fluxNames.filter { !$0.hasPrefix("tokenizer/") })
        #expect(throws: CLIError.self) { try store.checkMLX(dir) }
    }

    @Test func generationSubfoldersSkipCodeAndRefuseSymlinks() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let dir = try pack(root, type: "flux2-klein-4b", fluxNames + ["transformer/run.sh", "vae/hook.py", "tokenizer/x.safetensors"])
        let found = Set(try store.mlxFiles(dir).map { store.mlxRelativePath($0, in: dir) })
        #expect(found == Set(fluxNames + ["config.json"]))
        let outside = root.appendingPathComponent("outside.safetensors")
        try Data("{}".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("transformer/1.safetensors"), withDestinationURL: outside)
        #expect(throws: CLIError.self) { try store.mlxFiles(dir) }
    }

    @Test func generationPacksAreCatalogedWithKindAndLicense() throws {
        let flux = try #require(ModelCatalog.entries["flux2-klein-4b"])
        #expect(flux.kind == .imageGeneration && flux.license == "Apache-2.0")
        let ltx = try #require(ModelCatalog.entries["ltx-2.5-video"])
        #expect(ltx.kind == .videoGeneration && ltx.license.hasPrefix("LicenseRef-"))
        // LTX does not fit a 16 GB Mac; FLUX.2 klein does.
        let sixteen: UInt64 = 16 << 30
        #expect(ModelMemoryFit(modelBytes: ltx.bytes, totalMemory: sixteen) == .tooBig)
        #expect(ModelMemoryFit(modelBytes: flux.bytes, totalMemory: sixteen) != .tooBig)
    }

    @Test func theVoiceModelBringsThePartThatHears() throws {
        let id = "hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M"
        let receipt = try #require(try ModelCatalog.huggingFaceReceipt(id))
        #expect(receipt.storedNames == ["model.gguf", "mmproj.gguf"] && receipt.shards == nil)
        #expect(receipt.totalBytes == ModelCatalog.entries[id]?.bytes)
        let terms = try #require(ModelCatalog.entries[id]?.terms)
        #expect(terms.name == "LFM Open License 1.0" && terms.isRestricted && terms.limit?.contains("$10 million") == true)
        #expect(terms.url?.absoluteString.hasSuffix("/LFM3-Audio-2B-GGUF/blob/16545e15b5d3a32fb419bc7a35a5874eff7ff830/LICENSE") == true)
        // Models without one are unchanged.
        #expect(try ModelCatalog.huggingFaceReceipt("hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S")?.projector == nil)
    }

    @Test func compactCodingPacksUsePinnedReceiptsAndOnlyOfferDoryWithItsEngine() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(try ModelCatalog.huggingFaceReceipt(LlamaServer.doryID)?.totalBytes == 2_693_927_648)
        #expect(try ModelCatalog.huggingFaceReceipt(LlamaServer.frogID)?.totalBytes == 2_736_583_328)
        let ids = store.list(includeCatalog: true).map(\.id)
        #expect(ids.contains(LlamaServer.frogID))
        #expect(!ids.contains(LlamaServer.doryID))
        let bin = root.appending(path: "llama-dory/dory-c7a20095/llama-server")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
        #expect(store.list(includeCatalog: true).contains { $0.id == LlamaServer.doryID })
        let args = LlamaServer.arguments(executable: bin.path, model: (root, "dory"), endpoint: ("localhost", 8092),
                                         keyFile: root, cpuMoELayers: 0, architecture: "dory2")
        #expect(args.contains("4096") && args.contains("f16") && args.contains("--override-kv"))
    }

    @Test func everyCatalogModelSaysItsLicenseAndLimits() throws {
        for (id, entry) in ModelCatalog.entries {
            let terms = try #require(entry.terms, "\(id) has no license")
            #expect(terms.url != nil, "\(id)")
            #expect(terms.isRestricted == (terms.limit != nil), "\(id)")
        }
        let ltx = try #require(ModelCatalog.entries["ltx-2.5-video"]?.terms)
        #expect(ltx.name == "LTX-2 Community License" && ltx.limit?.contains("$10 million") == true)
        #expect(ltx.url?.absoluteString == "https://huggingface.co/ddalcu/LTX-2.5-MLX-Serve-4bit/blob/e8f8c97cd6e4ff9c997e0d382c027ad9b61776bb/LICENSE.md")
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let listed = try #require(store.list(includeCatalog: true).first { $0.id == "gemma4" })
        #expect(listed.license?.name == "Apache 2.0" && listed.license?.isRestricted == false)
        // The app reads this list as JSON.
        #expect(try JSONDecoder().decode(LocalModel.self, from: JSONEncoder().encode(listed)).license == listed.license)
    }

    @Test func catalogEntriesAreWellFormed() {
        for (id, entry) in ModelCatalog.entries {
            // A Hugging Face GGUF pin keeps its repo's quant folder ("UD-IQ1_S/…gguf"); its ID is the hf.co reference.
            let hfQuant = (try? LocalModelHuggingFace.Reference(id))?.quantization
            #expect(ModelStore.validID(id) || hfQuant != nil)
            #expect(entry.baseURL.hasPrefix("https://huggingface.co/") && entry.baseURL.hasSuffix("/"))
            if entry.backend == .mlx {
                // A pinned 40-character commit, never a branch.
                let commit = entry.baseURL.components(separatedBy: "/resolve/").last?.dropLast() ?? ""
                #expect(commit.count == 40 && commit.allSatisfy(\.isHexDigit), "\(id) must pin a commit")
            }
            for file in entry.files {
                #expect(file.bytes > 0 && file.sha256.hasPrefix("sha256:") && file.sha256.count == 71, "\(id)/\(file.name)")
                #expect(!file.name.hasPrefix("/") && !file.name.contains(".."), "\(id)/\(file.name)")
                // Only the one-level subfolders the importer accepts.
                let parts = file.name.split(separator: "/")
                #expect(parts.count == 1 || (parts.count == 2 && ModelStore.mlxSubfolders[String(parts[0])]?.contains((file.name as NSString).pathExtension) == true)
                        || (parts.count == 2 && String(parts[0]).uppercased() == hfQuant && file.name.hasSuffix(".gguf")), "\(id)/\(file.name)")
            }
        }
    }

    @Test func apiModelsAreCatalogedWithKindAndLicense() throws {
        let expected: [String: LocalModelKind] = ["qwen3-embedding-0.6b": .embeddings, "qwen3-asr-0.6b": .speechToText, "kokoro-82m": .textToSpeech]
        for (id, kind) in expected {
            let entry = try #require(ModelCatalog.entries[id])
            #expect(entry.kind == kind && entry.backend == .mlx && entry.license == "Apache-2.0")
        }
        #expect(ModelCatalog.entries["gemma4"]?.kind == .chat)
        // The embedding pooling falls back to the folder name, so the id must keep the word.
        #expect(expected.first { $0.value == .embeddings }?.key.contains("embedding") == true)
    }

    @Test func listCarriesTheKindFromTheCatalog() throws {
        let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
        let models = Dictionary(uniqueKeysWithValues: store.list(includeCatalog: true).map { ($0.id, $0.kind) })
        #expect(models["kokoro-82m"] == .textToSpeech && models["qwen3.5-2b"] == .chat && models["qwen3.5-4b"] == .chat && models["gemma4-e4b"] == .chat)
    }
}
