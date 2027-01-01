import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleModels

@Suite struct LlamaServerTests {
    private let root = testFolder.appendingPathComponent("llama-server-tests-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    /// A GGUF v3 header: a uint32 first, then `general.architecture`, as writers order them.
    private func gguf(_ architecture: String, name: String = "model.gguf") throws -> URL {
        var data = Data("GGUF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ text: String) { append(UInt64(text.utf8.count)); data.append(contentsOf: text.utf8) }
        append(UInt32(3)); append(UInt64(0)); append(UInt64(2))
        string("general.quantization_version"); append(UInt32(4)); append(UInt32(2))
        string("general.architecture"); append(UInt32(8)); string(architecture)
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func routesOnlyArchitecturesMLXServeCannotRun() throws {
        #expect(LlamaServer.architecture(ofGGUF: try gguf("qwen4exp")) == "qwen4exp")
        #expect(LlamaServer.handles(try gguf("qwen4exp")))
        #expect(LlamaServer.handles(try gguf("inkling2_loop", name: "inkling.gguf")))
        #expect(LlamaServer.handles(try gguf("muse-glimmer", name: "glimmer.gguf")))
        #expect(!LlamaServer.handles(try gguf("gemma4", name: "gemma.gguf")))
        #expect(!LlamaServer.handles(try gguf("qwen4exp", name: "model.mlx")))
        #expect(LlamaServer.handles(try gguf("qwen4exp", name: "sha256-0f3a")))   // an Ollama blob has no extension
        let junk = root.appendingPathComponent("junk.gguf")
        try Data("not a gguf".utf8).write(to: junk)
        #expect(!LlamaServer.handles(junk))
        #expect(!LlamaServer.handles(root.appendingPathComponent("missing.gguf")))
    }

    @Test func aVoiceModelRunsOnLlamaCPPWithThePartThatHears() throws {
        let weights = try gguf("lfm3")
        #expect(LlamaServer.projector(beside: weights) == nil)
        let plain = LlamaServer.arguments(executable: "/x", model: (weights, "m"), endpoint: ("127.0.0.1", 1), keyFile: weights, cpuMoELayers: 0)
        #expect(!plain.contains("--mmproj"))
        let projector = try gguf("clip", name: "mmproj.gguf")
        // Someone's own import or a borrowed folder can hold a file of that name. The model stays where it was.
        #expect(LlamaServer.projector(beside: weights) == nil && !LlamaServer.handles(weights, physicalMemory: 64 << 30))
        func receipt(_ part: LocalModelHuggingFace.Shard?) throws {
            let receipt = try LocalModelHuggingFace.Receipt(
                logicalID: "hf.co/org/repo:Q4_K_M", revision: String(repeating: "a", count: 40), filename: "voice-Q4_K_M.gguf",
                sha256: "sha256:" + String(repeating: "b", count: 64), bytes: 100, projector: part)
            try JSONEncoder().encode(receipt).write(to: weights.deletingLastPathComponent().appendingPathComponent("receipt.json"))
        }
        try receipt(nil)
        #expect(LlamaServer.projector(beside: weights) == nil)
        try receipt(.init(filename: "mmproj-voice.gguf", sha256: "sha256:" + String(repeating: "c", count: 64), bytes: 50))
        #expect(LlamaServer.projector(beside: weights) == projector && LlamaServer.handles(weights, physicalMemory: 64 << 30))
        #expect(!LlamaServer.needsLargeMac(weights))
        let voice = LlamaServer.arguments(executable: "/x", model: (weights, "m"), endpoint: ("127.0.0.1", 1), keyFile: weights, cpuMoELayers: 0,
                                          projector: projector)
        #expect(voice.firstIndex(of: "--mmproj").map { voice[$0 + 1] } == projector.path)
    }

    /// A GGUF header with the layer, head and window keys a cache estimate reads, written in the order llama.cpp does.
    private func gguf(_ architecture: String, name: String, numbers: [(String, UInt32)], perLayerKVHeads: [UInt32]? = nil) throws -> URL {
        var data = Data("GGUF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ text: String) { append(UInt64(text.utf8.count)); data.append(contentsOf: text.utf8) }
        append(UInt32(3)); append(UInt64(0)); append(UInt64(2 + numbers.count + (perLayerKVHeads == nil ? 0 : 1)))
        string("general.architecture"); append(UInt32(8)); string(architecture)
        for (key, value) in numbers { string("\(architecture).\(key)"); append(UInt32(4)); append(value) }
        if let heads = perLayerKVHeads {
            string("\(architecture).attention.head_count_kv"); append(UInt32(9)); append(UInt32(4)); append(UInt64(heads.count))
            heads.forEach { append($0) }
        }
        string("tokenizer.ggml.model"); append(UInt32(8)); string("gpt2")
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private static let qwen3Small: [(String, UInt32)] = [("block_count", 28), ("attention.head_count", 16), ("attention.head_count_kv", 8),
                                                         ("attention.key_length", 128), ("attention.value_length", 128)]

    @Test func aGGUFWhoseCacheOnMLXServeWouldNotFitMovesToLlamaCPP() throws {
        let gib: UInt64 = 1 << 30
        let qwen3 = try gguf("qwen3", name: "qwen3-0.6b.gguf", numbers: Self.qwen3Small)
        // 28 layers x 8 KV heads x 256 values x 2 bytes = 114,688 bytes a token; 4 x 32,768 tokens is 15 GB.
        #expect(LlamaServer.kvBytesPerToken(ofGGUF: qwen3) == 114_688)
        #expect(LlamaServer.mlxServeCacheBytes(ofGGUF: qwen3, physicalMemory: 16 * gib) == 114_688 * 4 * 32768)
        #expect(LlamaServer.handles(qwen3, physicalMemory: 16 * gib))
        #expect(LlamaServer.handles(qwen3, physicalMemory: 8 * gib))
        #expect(!LlamaServer.needsLargeMac(qwen3))
        #expect(!LlamaServer.handles(qwen3, physicalMemory: 64 * gib))   // a big Mac holds the cache
        #expect(LlamaServer.contextTokens(physicalMemory: 16 * gib, architecture: "qwen3", kvBytesPerToken: 114_688) == 32768)
        #expect(LlamaServer.contextTokens(physicalMemory: 16 * gib, architecture: "qwen3", kvBytesPerToken: 400_000) == 8192)
        let reduced = LlamaServer.arguments(executable: "/x", model: (qwen3, "m"), endpoint: ("127.0.0.1", 1), keyFile: qwen3, cpuMoELayers: 0,
                                            architecture: "qwen3", kvBytesPerToken: 114_688, contextTokens: 4096)
        #expect(reduced.firstIndex(of: "-c").map { reduced[$0 + 1] } == "4096")
    }

    @Test func contextCostFollowsTheEngineThatRunsTheModel() throws {
        let gib: UInt64 = 1 << 30
        let qwen3 = try gguf("qwen3", name: "cost.gguf", numbers: Self.qwen3Small)
        // llama.cpp: one q8_0 cache shared by all slots. mlx-serve: four F16 ones.
        #expect(LlamaServer.contextCost(ofGGUF: qwen3, physicalMemory: 16 * gib) == .init(bytesPerToken: 60_928, window: 32768))
        #expect(LlamaServer.contextCost(ofGGUF: qwen3, physicalMemory: 64 * gib) == .init(bytesPerToken: 4 * 114_688, window: 32768))
        // Three of four layers of this one keep no cache, which its per-layer numbers do not say.
        let hybrid = try gguf("qwen35", name: "hybrid-cost.gguf", numbers: Self.qwen3Small + [("full_attention_interval", 4)])
        #expect(LlamaServer.contextCost(ofGGUF: hybrid, physicalMemory: 16 * gib) == nil)
        #expect(LlamaServer.contextCost(ofGGUF: try gguf("llama", name: "bare-cost.gguf"), physicalMemory: 16 * gib) == nil)
    }

    @Test func aSlidingWindowModelStaysOnMLXServe() throws {
        // Gemma 4 E2B keeps most layers to a 512-token window, so the full-window arithmetic does not apply to it.
        let gemma = try gguf("gemma4", name: "gemma-e2b.gguf", numbers: [("block_count", 35), ("attention.head_count", 8),
                                                                          ("attention.head_count_kv", 1), ("attention.key_length", 512),
                                                                          ("attention.value_length", 512), ("attention.sliding_window", 512)])
        #expect(LlamaServer.kvBytesPerToken(ofGGUF: gemma) == nil)
        #expect(!LlamaServer.handles(gemma, physicalMemory: 16 << 30))
        // No cache keys at all: unchanged.
        #expect(!LlamaServer.handles(try gguf("llama", name: "bare.gguf"), physicalMemory: 16 << 30))
    }

    @Test func absurdHeaderNumbersAreRefusedInsteadOfCrashing() throws {
        let keys = ["block_count", "attention.head_count", "attention.head_count_kv", "attention.key_length", "attention.value_length"]
        for (index, bad) in keys.enumerated() {
            let numbers = keys.map { ($0, $0 == bad ? UInt32.max : 8) }
            #expect(LlamaServer.kvBytesPerToken(ofGGUF: try gguf("qwen3", name: "bad-\(index).gguf", numbers: numbers)) == nil)
        }
    }

    @Test func embeddingModelsKeepTheirEngineAndHugeNumbersNeverFit() throws {
        let large: [(String, UInt32)] = [("block_count", 24), ("attention.head_count", 16), ("embedding_length", 1024)]
        let bert = try gguf("bert", name: "bge.gguf", numbers: large)
        let pooled = try gguf("qwen3", name: "embed.gguf", numbers: Self.qwen3Small + [("pooling_type", 3)])
        #expect(!LlamaServer.handles(bert, physicalMemory: 16 << 30) && !LlamaServer.handles(pooled, physicalMemory: 16 << 30))
        let huge = try gguf("qwen3", name: "huge.gguf", numbers: [("block_count", 1023), ("attention.head_count", 16), ("attention.head_count_kv", (1 << 24) - 1),
                                                                  ("attention.key_length", (1 << 20) - 1), ("attention.value_length", (1 << 20) - 1)])
        #expect(LlamaServer.handles(huge, physicalMemory: 16 << 30))
        #expect(LlamaServer.contextTokens(physicalMemory: 16 << 30, architecture: "qwen3", kvBytesPerToken: .max) == 8192)
    }

    @Test func perLayerKVHeadsAreSummed() throws {
        let hybrid = try gguf("qwen3x", name: "hybrid.gguf", numbers: [("block_count", 4), ("attention.head_count", 16),
                                                                         ("attention.key_length", 128), ("attention.value_length", 128)],
                              perLayerKVHeads: [0, 2, 0, 2])
        #expect(LlamaServer.kvBytesPerToken(ofGGUF: hybrid) == 4 * 256 * 2)
    }

    @Test func expertLayersOnTheCPUFollowInstalledMemory() {
        #expect(LlamaServer.cpuMoELayers(physicalMemory: 8 << 30) == nil)
        #expect(LlamaServer.cpuMoELayers(physicalMemory: (16 << 30) - 1) == nil)
        #expect(LlamaServer.cpuMoELayers(physicalMemory: 16 << 30) == 99)
        #expect(LlamaServer.cpuMoELayers(physicalMemory: 24 << 30) == 4)
        #expect(LlamaServer.cpuMoELayers(physicalMemory: 64 << 30) == 4)
    }

    @Test func expertsMoveToTheGPUOnlyWhenTheWholeModelFitsNow() {
        let gib: UInt64 = 1 << 30
        func layers(_ physical: UInt64, available: UInt64, pressure: Int32 = 1, model: UInt64) -> Int? {
            LlamaServer.cpuMoELayers(physicalMemory: physical, availableMemory: available, pressure: pressure, modelBytes: model)
        }
        let inkling: UInt64 = 8_486_237_632, qwen4: UInt64 = 21_272_334_624
        #expect(layers(16 * gib, available: inkling + 3 * gib, model: inkling) == 0)
        #expect(layers(16 * gib, available: inkling + 3 * gib - 1, model: inkling) == 99)
        #expect(layers(16 * gib, available: 16 * gib, pressure: 2, model: inkling) == 99)
        #expect(layers(16 * gib, available: 14 * gib, model: qwen4) == 99)
        #expect(layers(64 * gib, available: 40 * gib, model: qwen4) == 0)
        #expect(layers(64 * gib, available: 20 * gib, model: qwen4) == 4)
        #expect(layers(8 * gib, available: 8 * gib, model: 1) == nil)
        #expect(layers(16 * gib, available: 16 * gib, model: 0) == 99)
        #expect(layers(16 * gib, available: 16 * gib, model: 11 * gib) == 99)
    }

    @Test func expertsSplitByLayerWhenOnlyPartOfTheModelFits() {
        let gib: UInt64 = 1 << 30
        func layers(available: UInt64, pressure: Int32 = 1, model: UInt64 = 10 << 30) -> Int? {
            LlamaServer.cpuMoELayers(physicalMemory: 16 * gib, availableMemory: available, pressure: pressure, modelBytes: model,
                                     expertBytes: Array(repeating: gib, count: 8))
        }
        #expect(layers(available: 13 * gib, model: 9 * gib) == 0)
        // 1 GiB under the two-thirds cap stays free for KV and compute buffers.
        #expect(layers(available: 13 * gib) == 1)
        #expect(layers(available: 10 * gib) == 3)
        #expect(layers(available: 10 * gib - 1) == 4)
        #expect(layers(available: 5 * gib) == 8)
        #expect(layers(available: 5 * gib - 1) == 99)
        // Plenty free, but the GPU part stays under two thirds of RAM.
        #expect(layers(available: 16 * gib, model: 12 * gib) == 3)
        // Nothing fits on 24 GB: every expert layer on the CPU, never the tier's 4.
        #expect(LlamaServer.cpuMoELayers(physicalMemory: 24 * gib, availableMemory: 4 * gib, pressure: 1,
                                         modelBytes: 10 * gib, expertBytes: Array(repeating: gib, count: 8)) == 8)
        #expect(layers(available: 13 * gib, pressure: 2) == 99)
        #expect(layers(available: 13 * gib, model: 0) == 99)
    }

    @Test func expertBytesComeFromTheTensorList() throws {
        var data = Data("GGUF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ text: String) { append(UInt64(text.utf8.count)); data.append(contentsOf: text.utf8) }
        let tensors = [("token_embd.weight", 64), ("blk.0.ffn_up_exps.weight", 320), ("blk.0.attn_q.weight", 32),
                       ("blk.1.ffn_down_exps.weight", 96), ("blk.1.ffn_gate_exps.weight", 32), ("output.weight", 64)]
        append(UInt32(3)); append(UInt64(tensors.count)); append(UInt64(2))
        // Array metadata before the tensors, with a string longer than a key may be.
        string("tokenizer.ggml.tokens"); append(UInt32(9)); append(UInt32(8)); append(UInt64(1)); string(String(repeating: "a", count: 5000))
        string("tokenizer.ggml.scores"); append(UInt32(9)); append(UInt32(6)); append(UInt64(2)); append(UInt64(0))
        var offset: UInt64 = 0
        for (name, size) in tensors { string(name); append(UInt32(1)); append(UInt64(8)); append(UInt32(0)); append(offset); offset += UInt64(size) }
        data.append(Data(count: Int(offset)))
        let url = root.appendingPathComponent("experts.gguf")
        try data.write(to: url)
        #expect(LlamaServer.expertBytes(ofGGUF: url) == [320, 128])
        try data.prefix(5100).write(to: url)
        #expect(LlamaServer.expertBytes(ofGGUF: url).isEmpty)
        // No tensors, and a metadata value cut off before its end.
        data = Data("GGUF".utf8)
        append(UInt32(3)); append(UInt64(0)); append(UInt64(1)); string("general.file_type"); append(UInt32(4))
        try data.write(to: url)
        #expect(LlamaServer.expertBytes(ofGGUF: url).isEmpty)
    }

    @Test func splitModelsCountEveryShard() throws {
        let shards = [("q-00001-of-00002.gguf", 3), ("q-00002-of-00002.gguf", 5), ("other-00001-of-00002.gguf", 7),
                      ("q-extra-00002-of-00002.gguf", 13), ("q-00002-of-00009.gguf", 17), ("single.gguf", 11)]
        for (name, bytes) in shards {
            try Data(count: bytes).write(to: root.appendingPathComponent(name))
        }
        #expect(LlamaServer.gpuBytes(ofGGUF: root.appendingPathComponent("q-00001-of-00002.gguf")) == 8)
        #expect(LlamaServer.gpuBytes(ofGGUF: root.appendingPathComponent("single.gguf")) == 11)
        #expect(LlamaServer.gpuBytes(ofGGUF: root.appendingPathComponent("missing.gguf")) == 0)
        let link = root.appendingPathComponent("link.gguf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("single.gguf"))
        #expect(LlamaServer.gpuBytes(ofGGUF: link) == 11)
    }

    /// A split shard as unsloth writes the n-gram table: scalar `split.*` keys, then only the given tensors.
    private func shard(_ name: String, tensors: [String], declared: Int? = nil, cut: Int = 0) throws {
        var data = Data("GGUF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ text: String) { append(UInt64(text.utf8.count)); data.append(contentsOf: text.utf8) }
        append(UInt32(3)); append(UInt64(declared ?? tensors.count)); append(UInt64(1))
        string("split.no"); append(UInt32(2)); append(UInt16(1))
        for tensor in tensors { string(tensor); append(UInt32(2)); append(UInt64(8)); append(UInt64(4)); append(UInt32(0)); append(UInt64(0)) }
        if cut == 0 { data.append(Data(count: 1000)) }
        try data.dropLast(cut).write(to: root.appendingPathComponent(name))
    }

    @Test func aMalformedOrOversizedShardCountsAsGPU() throws {
        for (name, declared, cut) in [("a", 5000, 0), ("b", 1, 10), ("c", 1, 1)] {
            try Data(count: 300).write(to: root.appendingPathComponent("\(name)-00001-of-00002.gguf"))
            try shard("\(name)-00002-of-00002.gguf", tensors: ["per_layer_token_embd.weight"], declared: declared, cut: cut)
            #expect(LlamaServer.gpuBytes(ofGGUF: root.appendingPathComponent("\(name)-00001-of-00002.gguf")) > 300)
        }
    }

    @Test func theOnDiskTableShardIsNotCountedForTheGPU() throws {
        try Data(count: 300).write(to: root.appendingPathComponent("t-00001-of-00002.gguf"))
        try shard("t-00002-of-00002.gguf", tensors: ["per_layer_token_embd.weight"])
        #expect(LlamaServer.gpuBytes(ofGGUF: root.appendingPathComponent("t-00001-of-00002.gguf")) == 300)
        try Data(count: 300).write(to: root.appendingPathComponent("m-00001-of-00002.gguf"))
        try shard("m-00002-of-00002.gguf", tensors: ["per_layer_token_embd.weight", "blk.0.ffn_up_exps.weight"])
        #expect(LlamaServer.gpuBytes(ofGGUF: root.appendingPathComponent("m-00001-of-00002.gguf")) > 300)
    }

    /// The figure shown to the person is the same point at which a launch puts every layer on the GPU.
    @Test func memoryToFreeMatchesTheLaunchRule() throws {
        let model: UInt64 = 9_752_076_384, experts = [UInt64](repeating: 200 << 20, count: 40), mac: UInt64 = 16 << 30
        func layers(_ available: UInt64) -> Int? {
            LlamaServer.cpuMoELayers(physicalMemory: mac, availableMemory: available, pressure: 1, modelBytes: model, expertBytes: experts)
        }
        func need(_ cpuLayers: Int, model: UInt64 = model) -> UInt64? {
            LlamaServer.memoryForAllOnGPU(physicalMemory: mac, modelBytes: model, expertBytes: experts, cpuLayers: cpuLayers)
        }
        // Stopping gives back what the GPU holds, so that much available while running is enough for the next start.
        for cpu in [1, 15, 40] {
            let onGPU = model - UInt64(cpu) * (200 << 20), running = try #require(need(cpu))
            #expect(layers(running + onGPU) == 0)
            #expect(try #require(layers(running + onGPU - 1)) > 0)
        }
        // Asleep, the GPU part is free already, so the launch needs room for all of it.
        let asleep = LlamaServer.memoryForAllOnGPU(asleepWithModelBytes: model)
        #expect(layers(asleep) == 0)
        #expect(try #require(layers(asleep - 1)) > 0)
        #expect(LlamaServer.isSleeping(props: Data(#"{"is_sleeping":true,"model_path":"m"}"#.utf8)) == true)
        #expect(LlamaServer.isSleeping(props: Data("{}".utf8)) == nil)
        // Idle for a few minutes counts as asleep: llama.cpp has let go of the GPU part by then.
        let now = Date()
        #expect(!LlamaServer.mayHaveReleasedGPU(lastActivity: now.addingTimeInterval(-60), now: now))
        #expect(LlamaServer.mayHaveReleasedGPU(lastActivity: now.addingTimeInterval(-180), now: now))
        #expect(LlamaServer.mayHaveReleasedGPU(lastActivity: nil, now: now))
        #expect(need(99) == need(40))
        #expect(need(0) == nil)
        // The 2-bit file is over the GPU's share of a 16 GB Mac, so no amount of free memory helps.
        #expect(need(40, model: 11_876_524_128) == nil)
    }

    @Test func argvIsTheMeasuredSixteenGigabyteSet() throws {
        let key = URL(fileURLWithPath: "/models/key")
        let args = LlamaServer.arguments(executable: "/rt/llama-server", model: (url: URL(fileURLWithPath: "/w/a-00001-of-00002.gguf"),
                                                 alias: "unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S"),
                                         endpoint: (host: "127.0.0.1", port: 11434),
                                         keyFile: key, cpuMoELayers: try #require(LlamaServer.cpuMoELayers(physicalMemory: 16 << 30)))
        #expect(args == ["/rt/llama-server", "-m", "/w/a-00001-of-00002.gguf", "--alias", "unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S",
                         "--host", "127.0.0.1", "--port", "11434", "--api-key-file", "/models/key",
                         "-c", "8192", "-ngl", "999", "-fa", "on", "--jinja", "-ot", "per_layer_token_embd=CPU",
                         "--load-mode", "mmap", "--cache-type-k", "q8_0", "--cache-type-v", "q8_0", "--cache-ram", "1024", "--n-cpu-moe", "99"])
        // Never the settings that swapped at 16 GB, and the key never in argv.
        #expect(!args.contains("--spec-type") && !args.contains("--api-key"))
        let network = LlamaServer.arguments(executable: "x", model: (url: key, alias: "a"), endpoint: (host: "127.0.0.1", port: 1),
                                            keyFile: key, cpuMoELayers: 4, network: true)
        #expect(network.argument(after: "--host") == "0.0.0.0")
        #expect(network.last == "4")
    }

    @Test func contextGrowsWithMemorySoCodingAgentsFit() {
        #expect(LlamaServer.contextTokens(physicalMemory: 16 << 30, architecture: "qwen4exp") == 32768)
        #expect(LlamaServer.contextTokens(physicalMemory: 16 << 30) == 8192)
        #expect(LlamaServer.contextTokens(physicalMemory: 16 << 30, architecture: "inkling2_loop") == 16384)
        #expect(LlamaServer.contextTokens(physicalMemory: 24 << 30, architecture: "qwen4exp") == 32768)
        #expect(LlamaServer.contextTokens(physicalMemory: 48 << 30, architecture: "qwen4exp") == 131_072)
        // Architectures with a cache in every layer stay at 32K.
        #expect(LlamaServer.contextTokens(physicalMemory: 128 << 30, architecture: "inkling2_loop") == 32768)
        let args = LlamaServer.arguments(executable: "x", model: (url: URL(fileURLWithPath: "/m.gguf"), alias: "a"), endpoint: (host: "127.0.0.1", port: 1),
                                         keyFile: URL(fileURLWithPath: "/k"), cpuMoELayers: 0, physicalMemory: 64 << 30,
                                         architecture: "qwen4exp")
        #expect(args.argument(after: "-c") == "131072")
        #expect(args.argument(after: "--top-k") == "20" && args.argument(after: "--temp") == "1.0")
        #expect(LlamaServer.sampling(architecture: "inkling2_loop").isEmpty)
        #expect(LlamaServer.sampling(architecture: "muse-glimmer").argument(after: "--top-k") == "64")
        #expect(!LlamaServer.multiTokenPrediction(physicalMemory: 64 << 30, architecture: "muse-glimmer"))
        #expect(args.argument(after: "--ctx-checkpoints") == "8")
        #expect(LlamaServer.checkpoints(architecture: "inkling2_loop") == ["--ctx-checkpoints", "2"])
    }

    @Test func multiTokenPredictionOnlyFromTwentyFourGigabytes() throws {
        func args(_ memory: UInt64) throws -> [String] {
            LlamaServer.arguments(executable: "x", model: (url: URL(fileURLWithPath: "/m.gguf"), alias: "a"), endpoint: (host: "127.0.0.1", port: 1),
                                  keyFile: URL(fileURLWithPath: "/k"), cpuMoELayers: try #require(LlamaServer.cpuMoELayers(physicalMemory: memory)),
                                  multiTokenPrediction: LlamaServer.multiTokenPrediction(physicalMemory: memory))
        }
        #expect(!(try args(16 << 30)).contains("--spec-type"))
        #expect(!(try args((24 << 30) - 1)).contains("--spec-type"))
        for memory: UInt64 in [24 << 30, 64 << 30] {
            let tier = try args(memory)
            #expect(tier[try #require(tier.firstIndex(of: "--spec-type")) + 1] == "draft-mtp")
        }
    }

    @Test func repeatedTextIsReusedOnlyWhereMeasured() {
        func args(_ architecture: String?, mtp: Bool = false, projector: URL? = nil) -> [String] {
            LlamaServer.arguments(executable: "x", model: (url: URL(fileURLWithPath: "/m.gguf"), alias: "a"), endpoint: (host: "127.0.0.1", port: 1),
                                  keyFile: URL(fileURLWithPath: "/k"), cpuMoELayers: 0, multiTokenPrediction: mtp, architecture: architecture, projector: projector)
        }
        #expect(args("qwen35").argument(after: "--spec-type") == "ngram-mod")
        #expect(args("qwen35", mtp: true).argument(after: "--spec-type") == "draft-mtp")
        #expect(!args("qwen35", projector: URL(fileURLWithPath: "/p.gguf")).contains("--spec-type"))
        #expect(!args("qwen4exp").contains("--spec-type") && !args(nil).contains("--spec-type"))
    }

    @Test func keepAliveBecomesTheIdleSleep() throws {
        func args(_ keepAlive: String) throws -> [String] {
            LlamaServer.arguments(executable: "x", model: (url: URL(fileURLWithPath: "/m.gguf"), alias: "a"), endpoint: (host: "127.0.0.1", port: 1),
                                  keyFile: URL(fileURLWithPath: "/k"), cpuMoELayers: 10,
                                  idleSeconds: try LocalModelKeepAlive(keepAlive).idleEvictSeconds())
        }
        let five = try args("5m")
        #expect(five[try #require(five.firstIndex(of: "--sleep-idle-seconds")) + 1] == "300")
        let zero = try args("0")
        #expect(zero[try #require(zero.firstIndex(of: "--sleep-idle-seconds")) + 1] == "1")
        #expect(!(try args("-1")).contains("--sleep-idle-seconds"))
    }

    @Test func pinIsTheOfficialRelease() {
        let pin = LlamaServer.pin
        #expect(pin.url == "https://github.com/ggml-org/llama.cpp/releases/download/b13865/llama-b13865-bin-macos-arm64.tar.gz")
        #expect(pin.size == 17_997_488)
        #expect(pin.sha256 == "sha256:3c66f81d553a1727965b95798ad859924db0d38866ffb41ff2f146b4b2aee408")
        #expect(Digest.isValid(pin.sha256))
        #expect(pin.folder != MLXServeRuntime.pin.folder)
    }

    @Test func installVerifiesThePinAndKeepsMLXServe() throws {
        let files = FileManager.default
        let models = root.appendingPathComponent("models", isDirectory: true)
        let top = root.appendingPathComponent("tree/llama-b1", isDirectory: true)
        try files.createDirectory(at: top, withIntermediateDirectories: true)
        try Data("dylib".utf8).write(to: top.appendingPathComponent("libllama.dylib"))
        let exe = top.appendingPathComponent("llama-server")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let archive = root.appendingPathComponent("llama.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", top.deletingLastPathComponent().path, "."]
        try tar.run()
        tar.waitUntilExit()
        let mlx = models.appendingPathComponent("mlx-serve/26.11.4", isDirectory: true)
        try files.createDirectory(at: mlx, withIntermediateDirectories: true)
        let size = (try files.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let real = LlamaServer.pin
        func pin(size: UInt64, sha256: String) -> MLXServeRuntime.Pin {
            .init(version: "b1", url: real.url, size: size, sha256: sha256, folder: real.folder,
                  executable: real.executable, library: real.library, label: real.label)
        }
        let good = pin(size: size, sha256: try Digest.sha256(file: archive))
        #expect(throws: MLXServeError.self) {
            try MLXServeRuntime.install(archive: archive, into: models, pin: pin(size: size, sha256: "sha256:" + String(repeating: "0", count: 64)))
        }
        #expect(throws: MLXServeError.self) { try MLXServeRuntime.install(archive: archive, into: models, pin: pin(size: size + 1, sha256: good.sha256)) }
        #expect(MLXServeRuntime.executable(in: models, pin: good) == nil)
        let binary = try MLXServeRuntime.install(archive: archive, into: models, pin: good)
        #expect(binary.path == models.appendingPathComponent("llama-server/b1/llama-server").path)
        #expect(MLXServeRuntime.executable(in: models, pin: good) == binary)
        #expect(files.fileExists(atPath: mlx.path))
        try? files.removeItem(at: root)
    }
}

@Suite struct ModelMemoryWatchdogTests {
    private let start = Date(timeIntervalSince1970: 1_000)
    private let gib: UInt64 = 1 << 30

    @Test func criticalForFourSecondsStops() {
        var dog = ModelMemoryWatchdog(startSwap: 0)
        func stops(_ level: Int32, _ swap: UInt64, _ now: Date) -> Bool { dog.shouldStop(level: level, swapUsed: swap, now: now) }
        #expect(!stops(4, 0, start))
        #expect(!stops(4, 0, start + 3.9))
        #expect(stops(4, 0, start + 4))
    }

    @Test func aBreakInCriticalRestartsTheCount() {
        var dog = ModelMemoryWatchdog(startSwap: 0)
        func stops(_ level: Int32, _ swap: UInt64, _ now: Date) -> Bool { dog.shouldStop(level: level, swapUsed: swap, now: now) }
        _ = stops(4, 0, start)
        #expect(!stops(1, 0, start + 2))
        #expect(!stops(4, 0, start + 3))
        #expect(!stops(4, 0, start + 6))
        #expect(stops(4, 0, start + 7))
    }

    @Test func warningStopsOnlyWithSwapGrowthOverOneGigabyte() {
        var dog = ModelMemoryWatchdog(startSwap: 3 * gib)
        func stops(_ level: Int32, _ swap: UInt64, _ now: Date) -> Bool { dog.shouldStop(level: level, swapUsed: swap, now: now) }
        #expect(!stops(2, 4 * gib, start))
        #expect(stops(2, 4 * gib + 1, start))
        #expect(!stops(1, 9 * gib, start))
        #expect(!stops(2, 1 * gib, start))
    }

    @Test func availableMemoryIsWithinInstalledMemory() {
        let available = ModelMemoryWatchdog.availableMemory()
        #expect(available <= ProcessInfo.processInfo.physicalMemory)
    }

    @Test func watchesOnlyWhileTheModelMayBeLoaded() {
        #expect(ModelMemoryWatchdog.mayBeLoaded(lastActivity: start, idleSeconds: nil, now: start + 86_400))
        #expect(ModelMemoryWatchdog.mayBeLoaded(lastActivity: nil, idleSeconds: 300, now: start))
        #expect(ModelMemoryWatchdog.mayBeLoaded(lastActivity: start, idleSeconds: 300, now: start + 302))
        #expect(!ModelMemoryWatchdog.mayBeLoaded(lastActivity: start, idleSeconds: 300, now: start + 303))
    }

    @Test func messageIsPlainAndRecognised() {
        let message = ModelMemoryWatchdog.message(model: "Qwen 4 35B · 1-bit")
        #expect(message == "Stopped Qwen 4 35B · 1-bit to keep your Mac responsive: memory ran out")
        #expect(ModelMemoryWatchdog.isStopMessage(message + "\nlog tail"))
        #expect(!ModelMemoryWatchdog.isStopMessage("the model runtime exited (signal 9) before it answered"))
    }
}
