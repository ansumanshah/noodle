import CryptoKit
import Foundation
import NoodleModels

extension ModelStore {
    static func kind(ofGGUF url: URL) -> LocalModelKind {
        LlamaServer.architecture(ofGGUF: url)?.contains("bert") == true ? .embeddings : .chat
    }

    // shortcut: known Ollama-only layouts, not a load test; extend when a borrowed GGUF fails to start.
    static func unsupportedGGUF(_ url: URL) -> String? {
        guard let arch = LlamaServer.architecture(ofGGUF: url) else { return nil }
        if ["gptoss", "mllama"].contains(arch) { return "Made for Ollama's own engine (\(arch)). Noodle can't load it." }
        if LlamaServer.keys(ofGGUF: url).contains(arch + ".vision.block_count") {
            return "Packs its vision part the Ollama way. Noodle can't load it."
        }
        return nil
    }

    /// A model folder with weights in a format neither engine reads; nil when it is not clearly a model.
    func unsupportedWeights(_ folder: URL, within root: URL) -> (bytes: UInt64, reason: String)? {
        guard contained(folder, in: root) != nil,
              let config = contained(folder.appendingPathComponent("config.json"), in: root),
              (try? config.resourceValues(forKeys: [.fileSizeKey]).fileSize).map({ $0 <= 4 << 20 }) == true,
              let data = try? Data(contentsOf: config),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], json["model_type"] is String else { return nil }
        let weights = children(folder).filter { ["safetensors", "bin"].contains($0.pathExtension) }
        let sizes = weights.compactMap { contained($0, in: root).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }
        // A missing or escaping file means a half or unsafe download, which is skipped rather than explained.
        guard !weights.isEmpty, sizes.count == weights.count,
              !weights.contains(where: { $0.pathExtension == "safetensors" && isMLXWeights($0.resolvingSymlinksInPath()) }) else { return nil }
        let bytes = sizes.reduce(UInt64(0)) { $0 + UInt64($1) }
        if let method = (json["quantization_config"] as? [String: Any])?["quant_method"] as? String {
            return (bytes, "Uses \(method.uppercased()) quantization. Noodle runs MLX and GGUF models.")
        }
        return (bytes, "PyTorch weights. Noodle runs MLX and GGUF models.")
    }

    /// Weight file sizes plus 4 KB from the start, the end and (safetensors) the start of the tensor data: tells
    /// copies of one model apart from fine-tunes with the same header, without hashing gigabytes.
    private func fingerprint(_ url: URL) -> String? {
        let files = isDirectory(url) ? children(url).filter { $0.pathExtension == "safetensors" } : [url]
        let sizes = files.compactMap { try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize }.sorted()
        guard let first = files.first, let handle = try? FileHandle(forReadingFrom: first.resolvingSymlinksInPath()),
              let size = try? handle.seekToEnd() else { return nil }
        defer { try? handle.close() }
        func read(at offset: UInt64, _ count: Int = 4096) -> Data {
            guard offset < size, (try? handle.seek(toOffset: offset)) != nil else { return Data() }
            return (try? handle.read(upToCount: count)) ?? Data()
        }
        var sample = read(at: 0) + read(at: size > 4096 ? size - 4096 : 0)
        if first.pathExtension == "safetensors" {
            let header = read(at: 0, 8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if header < size { sample += read(at: 8 + header) }
        }
        return "\(sizes) " + SHA256.hash(data: sample).map { String(format: "%02x", $0) }.joined()
    }

    /// Adds other apps' models, listing each set of weights once: Noodle's own copy first, then a loadable one.
    /// Ones Noodle cannot load are only for the library (`catalog`), so nothing else ever picks them.
    func addExternalModels(to byID: inout [String: LocalModel], library: Bool) {
        let scanned = externalModels(refresh: library)
        guard !scanned.isEmpty else { return }
        var seen = Set(byID.keys.compactMap { id in (try? path(for: id)).flatMap(fingerprint) })
        let order = [Self.ollamaPrefix: 2, "hf-": 1]
        let found = scanned.sorted {
            ($0.unsupported == nil ? 0 : 1, order[$0.prefix] ?? 0, $0.id) < ($1.unsupported == nil ? 0 : 1, order[$1.prefix] ?? 0, $1.id)
        }
        for model in found where byID[model.id] == nil && (library || model.unsupported == nil) {
            if let print = fingerprint(model.url), !seen.insert(print).inserted { continue }
            var local = LocalModel(id: model.id, name: model.name, bytes: model.bytes, installed: model.unsupported == nil,
                                   downloadable: false, backend: model.backend, kind: model.kind)
            local.source = model.prefix == "hf-" ? "Hugging Face cache" : externalSource(model.id)
            local.location = model.url.path
            local.unsupported = model.unsupported
            byID[model.id] = local
        }
    }
}
