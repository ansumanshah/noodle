import Foundation
import NoodleCore

/// Upstream llama.cpp's `llama-server`, used only for GGUF architectures the pinned mlx-serve cannot run (ADR 0025).
/// Installed through `MLXServeRuntime` with its own pin. Delete this engine once mlx-serve runs them.
public enum LlamaServer {
    public static let version = "b13007"
    public static let pin = MLXServeRuntime.Pin(
        version: version,
        url: "https://github.com/ggml-org/llama.cpp/releases/download/\(version)/llama-\(version)-bin-macos-arm64.tar.gz",
        size: 17_078_784,
        sha256: "sha256:0b1f700ab0f40d4f147078c601a772503c4b70c02e93bff38b697917c6bbb60d",
        folder: "llama-server", executable: "llama-server", library: "libllama.dylib", label: "llama.cpp")

    /// GGUF `general.architecture` values mlx-serve 26.11.4 rejects.
    public static let architectures: Set<String> = ["qwen4exp", "inkling2_loop"]

    public static let tooLittleMemory = "This model needs a Mac with 16 GB of memory or more."

    /// Whether `weights` must run on llama.cpp. Everything else stays on mlx-serve.
    public static func handles(_ weights: URL) -> Bool {
        weights.pathExtension == "gguf" && architecture(ofGGUF: weights).map(architectures.contains) == true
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

    /// Room kept free beside a model whose experts all sit on the GPU: KV cache, compute buffers and an app opening.
    public static let allOnGPUHeadroom: UInt64 = 3 << 30

    /// Expert layers on the CPU for this launch: none when the whole model plus `allOnGPUHeadroom` fits in memory
    /// available now and pressure is normal, otherwise the installed-memory tier. Decided once per launch; the memory
    /// watchdog still stops the server if apps later take the room.
    public static func cpuMoELayers(physicalMemory: UInt64, availableMemory: UInt64, pressure: Int32, modelBytes: UInt64) -> Int? {
        guard let tier = cpuMoELayers(physicalMemory: physicalMemory) else { return nil }
        // An unreadable model size (0) must not look like a model that fits; Metal caps the GPU working set near 2/3 of RAM.
        let fits = modelBytes > 0 && modelBytes <= physicalMemory / 3 * 2 && availableMemory >= modelBytes &+ allOnGPUHeadroom
        return pressure <= 1 && fits ? 0 : tier
    }

    /// Bytes of a GGUF plus its split siblings (`-00001-of-0000N`) that llama.cpp puts on the GPU. A shard holding only
    /// the per-layer n-gram table stays on disk (`-ot per_layer_token_embd=CPU` over mmap), so it is not counted.
    public static func gpuBytes(ofGGUF first: URL) -> UInt64 {
        func size(_ url: URL) -> UInt64 { UInt64((try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let name = first.lastPathComponent, folder = first.deletingLastPathComponent()
        guard let split = name.range(of: "-00001-of-") else { return size(first) }
        let prefix = String(name[..<split.lowerBound]) + "-", suffix = String(name[name.index(split.lowerBound, offsetBy: 6)...])
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return names.map(\.lastPathComponent).filter { $0.count == name.count && $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
            .map { folder.appendingPathComponent($0) }.filter { !holdsOnlyDiskTable($0) }.reduce(0) { $0 + size($1) }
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
    public static func multiTokenPrediction(physicalMemory: UInt64) -> Bool { physicalMemory >= 24 << 30 }

    // shortcut: 24-47 GB and 128K are unmeasured here; change after a bench on that tier.
    /// Context window per conversation (each of llama-server's slots gets all of it from one shared cache). Qwen 4
    /// keeps its cache in 10 of its 40 layers: 32K at 16 GB (a 26K prompt all-GPU, no swap growth, 16gb-big-models.md)
    /// so a coding agent's system prompt and tools fit, 128K from 48 GB (about 2 GB at q8_0). Other architectures pay
    /// for every layer: the measured 8K at 16 GB, 32K from 24 GB.
    public static func contextTokens(physicalMemory: UInt64, architecture: String? = nil) -> Int {
        if architecture == "qwen4exp" { return physicalMemory >= 48 << 30 ? 131_072 : 32768 }
        return physicalMemory >= 24 << 30 ? 32768 : 8192
    }

    /// Qwen's recommended sampling, used when a request sets none: llama-server's own defaults (temperature 0.8,
    /// top_k 40, min_p 0.05) are not what the model was tuned for.
    public static func sampling(architecture: String?) -> [String] {
        architecture == "qwen4exp" ? ["--temp", "1.0", "--top-p", "0.95", "--top-k", "20", "--min-p", "0"] : []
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
                                 parallel: Int? = nil) -> [String] {
        [executable, "-m", model.url.path, "--alias", model.alias,
         "--host", network ? "0.0.0.0" : endpoint.host, "--port", String(endpoint.port), "--api-key-file", keyFile.path,
         "-c", String(contextTokens(physicalMemory: physicalMemory, architecture: architecture)), "-ngl", "999", "-fa", "on", "--jinja", "-ot", "per_layer_token_embd=CPU",
         "--load-mode", "mmap", "--cache-type-k", "q8_0", "--cache-type-v", "q8_0", "--cache-ram", "1024"]
            + (idleSeconds.map { ["--sleep-idle-seconds", String($0)] } ?? [])
            + (parallel.map { ["-np", String($0), "--kv-unified"] } ?? [])
            + (multiTokenPrediction ? ["--spec-type", "draft-mtp"] : [])
            + sampling(architecture: architecture)
            + ["--n-cpu-moe", String(cpuMoELayers)]
    }

    // shortcut: stops at the first array value; writers put general.architecture first, so it is found before any.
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

    mutating func start() -> (tensors: UInt64, keys: UInt64)? {
        guard read(UInt32.self) == 0x4655_4747, let version = read(UInt32.self), version >= 2,
              let tensors = read(UInt64.self), let keys = read(UInt64.self) else { return nil }
        return (tensors, keys)
    }

    /// Skips a scalar or string value; arrays return false.
    mutating func skip(type: UInt32) -> Bool {
        if type == 8 { return string() != nil }
        guard let size = Self.sizes[type] else { return false }
        offset += size
        return true
    }
}
