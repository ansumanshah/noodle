import CryptoKit
import Foundation
import NoodleModels

/// Models other tools already downloaded: LM Studio, Ollama and the Hugging Face hub cache. Read-only, never copied.
/// shortcut: scans on every call (two or three directory levels, no hashing), cache it if lists get slow.
extension ModelStore {
    struct ExternalModel {
        let id: String
        let name: String
        let url: URL
        let backend: LocalModelBackend
        let bytes: UInt64
        let slug: String
        let prefix: String
        var kind: LocalModelKind = .chat
        var unsupported: String?
    }

    /// Process-wide scan, so listing N models does not scan N times. The CLI is short-lived; `list` refreshes it.
    final class ExternalScan: @unchecked Sendable {
        private let lock = NSLock()
        private var models: [String: [ExternalModel]] = [:]
        func get(_ key: String, refresh: Bool = false, _ scan: () -> [ExternalModel]) -> [ExternalModel] {
            lock.lock(); defer { lock.unlock() }
            if refresh || models[key] == nil { models[key] = scan() }
            return models[key] ?? []
        }
    }

    private static let lmPrefix = "lmstudio-"
    private static let hfPrefix = "hf-"
    static let ollamaPrefix = "ollama-"

    private var externalEnabled: Bool { environment["NOODLE_MODEL_EXTERNAL"] != "0" }

    func externalRoots() -> [URL] {
        guard externalEnabled else { return [] }
        return [Self.lmStudioRoot(environment), Self.huggingFaceRoot(environment)].compactMap { $0 }
    }

    /// Every model store path lives under `directory` or the chosen weights folder; anything else is borrowed.
    func isExternal(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return ![directory, weights].contains { path.hasPrefix($0.standardizedFileURL.path + "/") }
    }

    func externalModel(_ id: String) -> ExternalModel? {
        guard [Self.lmPrefix, Self.hfPrefix, Self.ollamaPrefix].contains(where: id.hasPrefix) else { return nil }
        return externalModels(refresh: false).first { $0.id == id }
    }

    func externalSource(_ id: String) -> String {
        id.hasPrefix(Self.lmPrefix) ? "LM Studio" : id.hasPrefix(Self.ollamaPrefix) ? "Ollama" : "the Hugging Face cache"
    }

    func checkExternal(_ url: URL) throws {
        if let reason = externalModels(refresh: false).first(where: { $0.url.path == url.path })?.unsupported { throw CLIError(reason) }
        let ok = !isDirectory(url) ? (try? checkGGUF(url)) != nil
            : externalRoots().contains { externalMLXSize(url, within: $0) != nil }
        guard ok else { throw CLIError("the borrowed model at \(url.path) is no longer readable") }
    }

    /// The other app's model read from `url`, even when a chosen model folder puts it inside Noodle's own.
    /// Parents are resolved but not the last name, so a person's own symlink to such a file is still theirs.
    func borrowedModel(at url: URL, refresh: Bool = false) -> ExternalModel? {
        func place(_ url: URL) -> String {
            url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
        }
        let target = place(url)
        return externalModels(refresh: refresh).first { place($0.url) == target }
    }

    /// Scans once per process; only the library and the profile command ask again (the watchdog lists every second).
    func externalModels(refresh: Bool = false) -> [ExternalModel] {
        externalCache.get("all", refresh: refresh) { scanExternal() }
    }

    private func scanExternal() -> [ExternalModel] {
        guard externalEnabled else { return [] }
        var found: [ExternalModel] = []
        if let root = Self.lmStudioRoot(environment) { found += lmStudioModels(root) }
        if let root = Self.huggingFaceRoot(environment) { found += huggingFaceCacheModels(root) }
        if let root = Self.ollamaRoot(environment) { found += ollamaModels(root) }
        // Models that still collide all take a hash of their path, so none is dropped.
        let clashing = Dictionary(grouping: found, by: \.id).filter { $0.value.count > 1 }.keys
        return found.map { model in
            guard clashing.contains(model.id) else { return model }
            return ExternalModel(id: Self.externalID(model.prefix, model.slug, hash: model.slug + "\0" + model.url.path), name: model.name,
                                 url: model.url, backend: model.backend, bytes: model.bytes, slug: model.slug, prefix: model.prefix,
                                 kind: model.kind, unsupported: model.unsupported)
        }.sorted { $0.id < $1.id }
    }

    func children(_ url: URL) -> [URL] {
        let items = (try? files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return Array(items.sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(2_000))
    }

    func isDirectory(_ url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private func lmStudioModels(_ root: URL) -> [ExternalModel] {
        var out: [ExternalModel] = []
        for publisher in children(root) where isDirectory(publisher) {
            for folder in children(publisher) where isDirectory(folder) {
                let name = publisher.lastPathComponent + "/" + folder.lastPathComponent
                out += externalModels(in: folder, root: root, prefix: Self.lmPrefix, name: name)
            }
        }
        return out
    }

    private func huggingFaceCacheModels(_ root: URL) -> [ExternalModel] {
        var out: [ExternalModel] = []
        for repo in children(root) where repo.lastPathComponent.hasPrefix("models--") {
            let name = repo.lastPathComponent.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            let snapshots = repo.appendingPathComponent("snapshots", isDirectory: true)
            let main = (try? String(contentsOf: repo.appendingPathComponent("refs/main"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pinned = main.flatMap { $0.isEmpty || $0.contains("/") ? nil : snapshots.appendingPathComponent($0, isDirectory: true) }
            let newest = children(snapshots).filter(isDirectory).max {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a < b
            }
            guard let snapshot = pinned.flatMap({ isDirectory($0) ? $0 : nil }) ?? newest else { continue }
            out += externalModels(in: snapshot, root: root, prefix: Self.hfPrefix, name: name)
        }
        return out
    }

    /// One MLX model for the folder, else one model per GGUF file in it.
    private func externalModels(in folder: URL, root: URL, prefix: String, name: String) -> [ExternalModel] {
        func make(_ slug: String, _ label: String, _ url: URL, _ backend: LocalModelBackend, _ bytes: UInt64) -> ExternalModel? {
            let id = Self.externalID(prefix, slug)
            return Self.validID(id) ? ExternalModel(id: id, name: label, url: url, backend: backend, bytes: bytes, slug: slug, prefix: prefix) : nil
        }
        if let bytes = externalMLXSize(folder, within: root) {
            return [make(name, name, folder, .mlx, bytes)].compactMap { $0 }
        }
        let ggufs = children(folder).compactMap { file -> ExternalModel? in
            let stem = file.deletingPathExtension().lastPathComponent
            // Only the first shard of a split GGUF is a model.
            let shard = stem.range(of: #"-\d{5}-of-\d{5}$"#, options: .regularExpression)
            guard file.pathExtension.lowercased() == "gguf", !stem.lowercased().contains("mmproj"),
                  shard == nil || stem.contains("-00001-of-"),
                  let bytes = externalGGUFSize(file, within: root) else { return nil }
            var model = make(name + "/" + stem, name + " " + stem, file, .llamaCPP, bytes)
            model?.kind = Self.kind(ofGGUF: file)
            model?.unsupported = Self.unsupportedGGUF(file)
            return model
        }
        // Only a folder with nothing loadable is explained: a GGUF often sits beside the original PyTorch weights.
        if ggufs.isEmpty, let other = unsupportedWeights(folder, within: root), var model = make(name, name, folder, .mlx, other.bytes) {
            model.unsupported = other.reason
            return [model]
        }
        return ggufs
    }

    /// Lowercase letters, digits and periods only, hyphen-separated, at most 63 characters.
    /// Names too long for the budget keep their head plus `-` and 6 hex of a SHA-256, so they stay distinct.
    static func externalID(_ prefix: String, _ slug: String, hash: String? = nil) -> String {
        var out = ""
        for ch in slug.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == ".") { out.append(ch) } else if out.last != "-" { out.append("-") }
        }
        let dash = CharacterSet(charactersIn: "-")
        let budget = 63 - prefix.count
        guard out.count > budget || hash != nil else { return prefix + out.trimmingCharacters(in: dash) }
        let digest = SHA256.hash(data: Data((hash ?? slug).utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
        return prefix + String(out.prefix(budget - 7)).trimmingCharacters(in: dash) + "-" + digest
    }
}
