import Foundation
import NoodleCore

/// Upstream llama.cpp's `llama-server`, used only for GGUF architectures the pinned mlx-serve cannot run (ADR 0025).
/// Installed through `MLXServeRuntime` with its own pin. Delete this engine once mlx-serve runs them.
public enum LlamaServer {
    public static let doryID = "hf.co/niruai/NVIDIA-Nemotron-Labs-Dory2.0-4B-GGUF:Q4_K_M"
    public static let frogID = "hf.co/bartowski/Tiiny_OpenFrogNano-4B-GGUF:Q4_K_M"
    public static let doryVersion = "dory-c7a20095"

    /// Only present on hosts with the separately built Dory fork. Never fetch it as an upstream release.
    public static func doryExecutable(in directory: URL) -> URL? {
        let binary = directory.appending(path: "llama-dory").appending(path: doryVersion).appending(path: "llama-server")
        return FileManager.default.isExecutableFile(atPath: binary.path) ? binary : nil
    }

    public static let version = "b13865"
    public static let pin = MLXServeRuntime.Pin(
        version: version,
        url: "https://github.com/ggml-org/llama.cpp/releases/download/\(version)/llama-\(version)-bin-macos-arm64.tar.gz",
        size: 17_997_488,
        sha256: "sha256:3c66f81d553a1727965b95798ad859924db0d38866ffb41ff2f146b4b2aee408",
        folder: "llama-server", executable: "llama-server", library: "libllama.dylib", label: "llama.cpp")

    /// GGUF `general.architecture` values that go to llama.cpp: mlx-serve rejected the first two (last checked on 26.11.4), and
    /// Muse Glimmer 1.5 needs llama.cpp b13494 or later, newer than the one inside mlx-serve.
    public static let architectures: Set<String> = ["qwen4exp", "inkling2_loop", "muse-glimmer"]

    public static let tooLittleMemory = "This model needs a Mac with 16 GB of memory or more."

    /// Whether `weights` run on llama.cpp: an architecture mlx-serve cannot run, or a GGUF whose cache there would not fit.
    /// Everything else stays on mlx-serve.
    public static func handles(_ weights: URL, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory, model: String? = nil) -> Bool {
        // Ollama stores GGUF weights as blobs with no extension.
        guard ["gguf", ""].contains(weights.pathExtension), let architecture = architecture(ofGGUF: weights) else { return false }
        if architecture == "dory2" || model == frogID { return true }
        if architectures.contains(architecture) || projector(beside: weights) != nil { return true }
        return !mlxServeFits(weights, physicalMemory: physicalMemory)
    }

    static let projectorName = "mmproj.gguf"

    /// The part of a voice model that hears and speaks, installed beside its weights. Only llama.cpp holds a spoken
    /// conversation (`/v1/realtime`), so these models go there. Only one that Noodle's own receipt names counts: imported
    /// and borrowed models can have any file of that name next to them.
    public static func projector(beside weights: URL) -> URL? {
        let bundle = weights.deletingLastPathComponent(), file = bundle.appendingPathComponent(projectorName)
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: bundle.appendingPathComponent("receipt.json")),
              let receipt = try? JSONDecoder().decode(LocalModelHuggingFace.Receipt.self, from: data) else { return nil }
        return receipt.projector == nil ? nil : file
    }

    /// Whether `weights` are one of the architectures only llama.cpp runs, which need a 16 GB Mac.
    public static func needsLargeMac(_ weights: URL) -> Bool {
        architecture(ofGGUF: weights).map(architectures.contains) == true
    }

    /// Sequences mlx-serve keeps per GGUF: 26.12.6 ignores `--llama-cache-entries` and `--llama-kv-quant` for a model
    /// loaded on demand (backlog), so each keeps four windows of F16 cache.
    static let mlxServeSequences: UInt64 = 4

    /// F16 cache mlx-serve keeps for a GGUF, nil when the header does not say (those stay on mlx-serve).
    public static func mlxServeCacheBytes(ofGGUF url: URL, physicalMemory: UInt64) -> UInt64? {
        kvBytesPerToken(ofGGUF: url).map {
            let tokens = mlxServeSequences * UInt64(MLXServeLaunch.contextTokens(for: .llamaCPP, physicalMemory: physicalMemory))
            let (bytes, overflow) = $0.multipliedReportingOverflow(by: tokens)
            return overflow ? .max : bytes
        }
    }

    /// Whether the weights and that cache fit the model memory budget of this Mac.
    static func mlxServeFits(_ weights: URL, physicalMemory: UInt64) -> Bool {
        guard let cache = mlxServeCacheBytes(ofGGUF: weights, physicalMemory: physicalMemory) else { return true }
        let (need, overflow) = ModelMemoryBudget.need(modelBytes: gpuBytes(ofGGUF: weights)).addingReportingOverflow(cache)
        return !overflow && need <= ModelMemoryBudget.bytes(totalMemory: physicalMemory)
    }

    // shortcut: 24 GB and up keep 4 on the CPU, unmeasured; lower it after a bench on that tier.
    /// MoE expert layers kept on the CPU, by installed memory; nil below 16 GB, where the model is not offered.
    /// 16 GB: every expert layer (99 covers all 40), the only setting that loaded with normal apps and a VM open
    /// (10-11 tok/s); 10 layers reached 14-20 tok/s on a quieter Mac but swapped under load; all on GPU swapped.
    public static func cpuMoELayers(physicalMemory: UInt64) -> Int? {
        switch physicalMemory {
        case ..<(16 << 30): nil
        case ..<(24 << 30): 99
        default: 4
        }
    }

    /// Room kept free beside the GPU part in available memory: KV cache, compute buffers and an app opening.
    public static let allOnGPUHeadroom: UInt64 = 3 << 30

    // shortcut: one estimate for both models; 3 GiB here would push Qwen off the GPU on 16 GB, where it was measured stable.
    /// KV cache and compute buffers, which share Metal's working set with the weights.
    public static let workingSetHeadroom: UInt64 = 1 << 30

    // shortcut: partial splits are unmeasured for speed (10 layers: 12 tok/s warm, 6 cold); bench one on a quiet Mac.
    /// Expert layers on the CPU for this launch: the fewest, from layer 0 up as `--n-cpu-moe` takes them, whose
    /// remaining GPU part fits in memory available now (with `allOnGPUHeadroom`) and under two thirds of RAM, Metal's
    /// working-set cap (with `workingSetHeadroom`). The installed-memory tier under pressure or with an unknown model
    /// size. When nothing fits, the tier or every layer with experts, whichever keeps more on the CPU.
    /// Decided once per launch; the memory watchdog still stops the server if apps later take the room.
    public static func cpuMoELayers(physicalMemory: UInt64, availableMemory: UInt64, pressure: Int32, modelBytes: UInt64,
                                    expertBytes: [UInt64] = []) -> Int? {
        guard let tier = cpuMoELayers(physicalMemory: physicalMemory) else { return nil }
        guard pressure <= 1, modelBytes > 0 else { return tier }
        var gpu = modelBytes
        for layers in 0...expertBytes.count {
            if layers > 0 { gpu -= min(gpu, expertBytes[layers - 1]) }
            if gpu &+ workingSetHeadroom <= physicalMemory / 3 * 2, availableMemory >= gpu &+ allOnGPUHeadroom { return layers }
        }
        return max(tier, expertBytes.count)
    }

    /// Memory that must be available while the model runs with `cpuLayers` on the CPU, so that its next start puts every
    /// layer on the GPU. Stopping gives back the GPU part, so only the CPU part and the headroom count. Nil when all of it
    /// is on the GPU already, or is too big for this Mac's GPU however much is free.
    public static func memoryForAllOnGPU(physicalMemory: UInt64, modelBytes: UInt64, expertBytes: [UInt64], cpuLayers: Int) -> UInt64? {
        let onCPU = min(modelBytes, expertBytes.prefix(max(0, cpuLayers)).reduce(0, +))
        guard onCPU > 0, modelBytes &+ workingSetHeadroom <= physicalMemory / 3 * 2 else { return nil }
        return onCPU &+ allOnGPUHeadroom
    }

    /// llama.cpp keeps GPU weights wired for 180 s after the last request (`GGML_METAL_RESIDENCY_KEEP_ALIVE_S`), then macOS
    /// counts them as free. Measured on b13865. A little early, so "there is room" is never said on memory counted twice.
    public static func mayHaveReleasedGPU(lastActivity: Date?, now: Date) -> Bool {
        lastActivity.map { now.timeIntervalSince($0) > 170 } ?? true
    }

    /// The same figure once the idle server has slept: its GPU part is free already, so the whole model must fit.
    public static func memoryForAllOnGPU(asleepWithModelBytes modelBytes: UInt64) -> UInt64 { modelBytes &+ allOnGPUHeadroom }

    /// `is_sleeping` in llama-server's `/props`, which it answers without waking. Nil when unreadable.
    public static func isSleeping(props: Data) -> Bool? {
        struct Props: Decodable { let is_sleeping: Bool }
        return (try? JSONDecoder().decode(Props.self, from: props))?.is_sleeping
    }

    /// Bytes of a GGUF plus its split siblings (`-00001-of-0000N`) that llama.cpp puts on the GPU. A shard holding only
    /// the per-layer n-gram table stays on disk (`-ot per_layer_token_embd=CPU` over mmap), so it is not counted.
    public static func gpuBytes(ofGGUF first: URL) -> UInt64 {
        gpuShards(ofGGUF: first).reduce(0) { $0 + fileSize($1) }
    }

    /// Expert tensor bytes per layer across the GPU shards, read from each shard's tensor list; empty when unreadable.
    public static func expertBytes(ofGGUF first: URL) -> [UInt64] {
        var layers: [Int: UInt64] = [:]
        for shard in gpuShards(ofGGUF: first) {
            guard let header = tensorList(ofGGUF: shard), header.bytes <= fileSize(shard) else { return [] }
            // A tensor ends where the next begins; the last at the end of the file (alignment padding is a few bytes).
            var end = fileSize(shard) - header.bytes
            for tensor in header.tensors.sorted(by: { $0.offset > $1.offset }) {
                guard tensor.offset <= end else { return [] }
                let parts = tensor.name.split(separator: ".")
                if parts.count > 2, parts[0] == "blk", let layer = Int(parts[1]), (0..<1024).contains(layer),
                   parts[2].hasSuffix("exps") {
                    layers[layer, default: 0] += end - tensor.offset
                }
                end = tensor.offset
            }
        }
        guard let last = layers.keys.max() else { return [] }
        return (0...last).map { layers[$0] ?? 0 }
    }

    /// A GGUF's tensor names and data offsets, and the header's length. Reads a prefix, four times longer until the
    /// header fits (the tokenizer arrays run to megabytes), so the weights are never loaded.
    private static func tensorList(ofGGUF url: URL) -> (tensors: [(name: String, offset: UInt64)], bytes: UInt64)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        for length in [16, 64, 256].map({ $0 << 20 }) {
            guard (try? handle.seek(toOffset: 0)) != nil, let data = try? handle.read(upToCount: length) else { return nil }
            if let list = tensorList(in: data) { return list }
            if data.count < length { return nil }
        }
        return nil
    }

    private static func tensorList(in data: Data) -> (tensors: [(name: String, offset: UInt64)], bytes: UInt64)? {
        var reader = GGUFHeader(data: data)
        guard let header = reader.start() else { return nil }
        for _ in 0..<header.keys {
            guard reader.string() != nil, let type = reader.read(UInt32.self), reader.skip(type: type) else { return nil }
        }
        var tensors: [(name: String, offset: UInt64)] = []
        for _ in 0..<header.tensors {
            guard let name = reader.string(), let dims = reader.read(UInt32.self), dims <= 8 else { return nil }
            reader.offset += 8 * Int(dims) + 4
            guard let offset = reader.read(UInt64.self) else { return nil }
            tensors.append((name, offset))
        }
        return (tensors, UInt64(reader.offset))
    }

    private static func fileSize(_ url: URL) -> UInt64 {
        UInt64((try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// `first` plus its split siblings, without the shard llama.cpp leaves on disk.
    private static func gpuShards(ofGGUF first: URL) -> [URL] {
        let name = first.lastPathComponent, folder = first.deletingLastPathComponent()
        guard let split = name.range(of: "-00001-of-") else { return [first] }
        let prefix = String(name[..<split.lowerBound]) + "-", suffix = String(name[name.index(split.lowerBound, offsetBy: 6)...])
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return names.map(\.lastPathComponent).filter { $0.count == name.count && $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
            .map { folder.appendingPathComponent($0) }.filter { !holdsOnlyDiskTable($0) }
    }

    // shortcut: a shard with array metadata (the first, with the tokenizer) counts as GPU; unsloth puts the table alone
    // in the last shard. Parse arrays if a pack mixes the table with other tensors in a metadata shard.
    /// Whether a GGUF shard's tensors are all `per_layer_token_embd`, the table llama.cpp leaves on disk.
    static func holdsOnlyDiskTable(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1 << 16) else { return false }
        var reader = GGUFHeader(data: data)
        guard let header = reader.start() else { return false }
        for _ in 0..<min(header.keys, 64) {
            guard reader.string() != nil, let type = reader.read(UInt32.self), reader.skip(type: type) else { return false }
        }
        guard header.tensors > 0, header.tensors <= 4096 else { return false }
        for _ in 0..<header.tensors {
            guard let tensor = reader.string(), tensor.hasPrefix("per_layer_token_embd"),
                  let dims = reader.read(UInt32.self), dims <= 8 else { return false }
            reader.offset += 8 * Int(dims) + 4 + 8
            guard reader.offset <= data.count else { return false }
        }
        return true
    }

    // shortcut: 24 GB and up is unmeasured; drop it there too if a bench shows swap.
    /// MTP speculative decoding pushed a 16 GB Mac into a memory warning with growing swap, so it starts at 24 GB.
    /// Never for Muse Glimmer: its file has no MTP head.
    public static func multiTokenPrediction(physicalMemory: UInt64, architecture: String? = nil) -> Bool {
        physicalMemory >= 24 << 30 && architecture != "muse-glimmer"
    }

    // shortcut: 24-47 GB, 128K and Inkling's 16K are unmeasured here; change after a bench on that tier.
    /// Context window per conversation (each of llama-server's slots gets all of it from one shared cache). Qwen 4
    /// keeps its cache in 10 of its 40 layers: 32K at 16 GB (a 26K prompt all-GPU, no swap growth, 16gb-big-models.md)
    /// so a coding agent's system prompt and tools fit, 128K from 48 GB (about 2 GB at q8_0). Inkling 2 gets 16K at
    /// 16 GB: q8_0 K+V is 8 KV heads x 128 x 2 x 34/32 = 2,176 bytes per layer-token; its 48 cache slots (24 layers,
    /// 6-17 looped 3 times) are 8 full-context and 40 window-1024 (4,608 cells). 16K is 272 + 382 = 654 MiB, under
    /// Qwen's 676 MiB at 32K (425 KV and indexer + 4 x 63 recurrent); 32K would be 926. Others: 8K, 32K from 24 GB.
    /// A model with a known `kvBytesPerToken` that mlx-serve could not hold (small, with a big cache) gets 32K at any size
    /// when its q8_0 cache for 32K, 17/32 of F16, is within an eighth of RAM (a 0.6B model: 2.0 GB at 16 GB), else 8K.
    public static func contextTokens(physicalMemory: UInt64, architecture: String? = nil, kvBytesPerToken: UInt64? = nil) -> Int {
        if architecture == "dory2" { return 4096 }
        if architecture == "qwen4exp" { return physicalMemory >= 48 << 30 ? 131_072 : 32768 }
        if physicalMemory >= 24 << 30 { return 32768 }
        if let kvBytesPerToken, !architectures.contains(architecture ?? "") {
            return kvBytesPerToken / 32 * 17 <= physicalMemory / 8 / 32768 ? 32768 : 8192
        }
        return architecture == "inkling2_loop" ? 16384 : 8192
    }

    // shortcut: at 128K (Qwen) and 32K (Inkling) a full conversation still exceeds --cache-ram; raise that on big Macs.
    /// Caps the per-conversation rollback checkpoints (default 32). b13007 stores them with the conversation in the
    /// prompt cache and drops an entry over `--cache-ram` whole. A checkpoint is about 63 MiB on Qwen 4 (30 recurrent
    /// layers) and 85-210 MiB on Inkling 2 (40 window layers), so 32 is 2 GiB or more (docs/architecture/models.md).
    public static func checkpoints(architecture: String?) -> [String] {
        switch architecture {
        case "qwen4exp": ["--ctx-checkpoints", "8"]
        case "inkling2_loop": ["--ctx-checkpoints", "2"]
        default: []
        }
    }

    /// Each model's recommended sampling, used when a request sets none: llama-server's own defaults (temperature 0.8,
    /// top_k 40, min_p 0.05) are not what the model was tuned for.
    public static func sampling(architecture: String?) -> [String] {
        switch architecture {
        case "qwen4exp": ["--temp", "1.0", "--top-p", "0.95", "--top-k", "20", "--min-p", "0"]
        case "muse-glimmer": ["--temp", "1.0", "--top-p", "0.95", "--top-k", "64"]  // from its model card
        default: []
        }
    }

    /// An explicit `-np` turns off the shared KV pool in b13007 (each slot gets n_ctx/N), so `--kv-unified` goes with it.
    /// The measured 16 GB argv. The key is read from `keyFile`, never argv. Thinking follows each request's toggle.
    /// `idleSeconds` is the keep-alive: llama-server sleeps (frees the model) after that long idle and reloads on the
    /// next request, as mlx-serve evicts. No `--cache-reuse`: qwen4exp's memory cannot shift, so b13007 disables it;
    /// a repeated prefix still skips its read-in through the prompt cache, held in RAM up to `--cache-ram` MiB (default
    /// 8192, half a 16 GB Mac; 1024 keeps a few chats warm without competing with the weights).
    public static func arguments(executable: String, model: (url: URL, alias: String), endpoint: (host: String, port: Int),
                                 keyFile: URL, cpuMoELayers: Int, idleSeconds: UInt32? = nil,
                                 multiTokenPrediction: Bool = false, network: Bool = false,
                                 physicalMemory: UInt64 = 16 << 30, architecture: String? = nil,
                                 parallel: Int? = nil, kvBytesPerToken: UInt64? = nil, contextTokens window: Int? = nil,
                                 projector: URL? = nil, diskCache: [String] = []) -> [String] {
        let dory = architecture == "dory2"
        let cache = dory ? "f16" : "q8_0"
        let overrides = dory ? ["--no-context-shift", "--reasoning", "on", "--override-kv",
                                 "dory2.num_loops=int:2,dory2.recurrent_kv_cache_mode=str:per_loop"] : []
        return [executable, "-m", model.url.path, "--alias", model.alias,
         "--host", network ? "0.0.0.0" : endpoint.host, "--port", String(endpoint.port), "--api-key-file", keyFile.path,
         "-c", String(window ?? contextTokens(physicalMemory: physicalMemory, architecture: architecture, kvBytesPerToken: kvBytesPerToken)),
         "-ngl", "999", "-fa", "on", "--jinja", "-ot", "per_layer_token_embd=CPU",
         "--load-mode", "mmap", "--cache-type-k", cache, "--cache-type-v", cache, "--cache-ram", "1024"]
            + overrides
            + (idleSeconds.map { ["--sleep-idle-seconds", String($0)] } ?? [])
            + (parallel.map { ["-np", String($0), "--kv-unified"] } ?? [])
            + (multiTokenPrediction ? ["--spec-type", "draft-mtp"]
               : projector == nil && architecture.map(repeatsText.contains) == true ? ["--spec-type", "ngram-mod"] : [])
            + sampling(architecture: architecture)
            // LFM3-Audio's model card: temperature 0 for text. How its voice is sampled is in the file.
            + (projector.map { ["--mmproj", $0.path, "--temp", "0"] } ?? [])
            + checkpoints(architecture: architecture)
            + diskCache
            + ["--n-cpu-moe", String(cpuMoELayers)]
    }

    /// Guesses the next words from text already in the chat, so rewriting a file goes faster; a wrong guess is thrown away.
    /// Only architectures measured with it (docs/architecture/models.md).
    static let repeatsText: Set<String> = ["qwen35"]

    // shortcut: reads 64 KiB, so it stops at the tokenizer arrays; writers put general.architecture first, so it is found before any.
    /// Reads `general.architecture` from a GGUF header.
    public static func architecture(ofGGUF url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1 << 16) else { return nil }
        var reader = GGUFHeader(data: data)
        guard let header = reader.start() else { return nil }
        for _ in 0..<min(header.keys, 64) {
            guard let key = reader.string(), let type = reader.read(UInt32.self) else { return nil }
            if type == 8 {
                guard let value = reader.string() else { return nil }
                if key == "general.architecture" { return value }
            } else if !reader.skip(type: type) {
                return nil
            }
        }
        return nil
    }
}

/// Little-endian reader over the start of a GGUF file: magic, version, tensor and key counts, then key/value pairs.
struct GGUFHeader {
    let data: Data
    var offset = 0
    // Scalar value types by GGUF type code: uint8 ... float64, string is 8, array is 9.
    static let sizes: [UInt32: Int] = [0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8]

    mutating func read<T: FixedWidthInteger>(_: T.Type) -> T? {
        guard offset >= 0, offset + MemoryLayout<T>.size <= data.count else { return nil }
        defer { offset += MemoryLayout<T>.size }
        return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }

    mutating func string() -> String? {
        guard let length = read(UInt64.self), length <= 1 << 12, offset + Int(length) <= data.count else { return nil }
        defer { offset += Int(length) }
        return String(decoding: data[offset..<offset + Int(length)], as: UTF8.self)
    }

    /// Skips a string of any length (a chat template is longer than `string()` allows).
    private mutating func skipString() -> Bool {
        guard let length = read(UInt64.self), offset <= data.count, length <= UInt64(data.count - offset) else { return false }
        offset += Int(length)
        return true
    }

    mutating func start() -> (tensors: UInt64, keys: UInt64)? {
        guard read(UInt32.self) == 0x4655_4747, let version = read(UInt32.self), version >= 2,
              let tensors = read(UInt64.self), let keys = read(UInt64.self) else { return nil }
        return (tensors, keys)
    }

    /// Skips a value of any type, arrays of scalars or strings included.
    mutating func skip(type: UInt32) -> Bool {
        if type == 8 { return skipString() }
        if type == 9 {
            guard let element = read(UInt32.self), let count = read(UInt64.self), count <= UInt64(data.count) else { return false }
            if element == 8 { return (0..<count).allSatisfy { _ in skipString() } }
            guard let size = Self.sizes[element] else { return false }
            offset += size * Int(count)
            return offset <= data.count
        }
        guard let size = Self.sizes[type] else { return false }
        offset += size
        return offset <= data.count
    }
}
