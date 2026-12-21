import Foundation
import NoodleModels

/// Ollama's store: `manifests/<host>/<namespace>/<name>/<tag>` names the blobs in `blobs/sha256-<hex>`.
extension ModelStore {
    static func ollamaRoot(_ env: [String: String]) -> URL? {
        let custom = env["OLLAMA_MODELS"].flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
        return existingDirectory(custom ?? (env["HOME"] ?? NSHomeDirectory()) + "/.ollama/models")
    }

    private struct OllamaManifest: Decodable {
        struct Layer: Decodable {
            let mediaType: String
            let digest: String
            let size: UInt64
        }
        let layers: [Layer]
    }

    func ollamaModels(_ root: URL) -> [ExternalModel] {
        var manifests = [root.appendingPathComponent("manifests", isDirectory: true)]
        for _ in 0..<4 { manifests = manifests.flatMap(children) }
        return manifests.compactMap { ollamaModel($0, root: root) }
    }

    private func ollamaModel(_ file: URL, root: URL) -> ExternalModel? {
        guard let real = contained(file, in: root),
              let size = try? real.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1 << 20,
              let data = try? Data(contentsOf: real),
              let manifest = try? JSONDecoder().decode(OllamaManifest.self, from: data),
              // Cloud models have no weights layer.
              let layer = manifest.layers.first(where: { $0.mediaType == "application/vnd.ollama.image.model" }),
              layer.digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil,
              let blob = contained(root.appendingPathComponent("blobs/" + layer.digest.replacingOccurrences(of: ":", with: "-")), in: root),
              // A half-finished pull is shorter than its manifest says.
              (try? blob.resourceValues(forKeys: [.fileSizeKey]).fileSize).map({ UInt64($0) }) == layer.size,
              (try? checkGGUF(blob)) != nil else { return nil }
        let parts = Array(file.pathComponents.suffix(4))
        var path = parts[0] == "registry.ollama.ai" ? Array(parts[1...2]) : Array(parts[0...2])
        if path.first == "library" { path.removeFirst() }
        let name = path.joined(separator: "/") + ":" + parts[3]
        let id = Self.externalID(Self.ollamaPrefix, name)
        guard Self.validID(id) else { return nil }
        let adapted = manifest.layers.contains { $0.mediaType == "application/vnd.ollama.image.adapter" }
        return ExternalModel(id: id, name: name, url: blob, backend: .llamaCPP, bytes: layer.size, slug: name,
                             prefix: Self.ollamaPrefix, kind: Self.kind(ofGGUF: blob),
                             unsupported: adapted ? "Has a LoRA adapter, which Noodle can't apply." : Self.unsupportedGGUF(blob))
    }
}
