import Foundation

/// Splash, mlx-serve's other engine: faster on long prompts, for a few big MLX models with a companion model beside them.
/// Off unless the person turns it on, because it has no JSON mode, forced tool calls or embeddings. Saved in
/// `<root>/models/splash.json`; it reaches the server as a launch argument.
public enum ModelSplash {
    private struct Saved: Codable { let enabled: Bool }

    public static func file(root: URL) -> URL { root.appendingPathComponent("models/splash.json") }

    public static func enabled(root: URL) -> Bool {
        guard let data = try? Data(contentsOf: file(root: root)) else { return false }
        return (try? JSONDecoder().decode(Saved.self, from: data))?.enabled == true
    }

    public static func set(_ enabled: Bool, root: URL) throws {
        let target = file(root: root)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Saved(enabled: enabled)).write(to: target, options: .atomic)
    }

    // shortcut: 32 GB is the smallest Mac that holds a 4-bit 27B and its companion; unmeasured, no such Mac here.
    public static let minimumMemory: UInt64 = 32 << 30

    public struct Mac: Sendable {
        public let memory: UInt64
        /// "Apple M4 Max"
        public let chip: String
        public let system: OperatingSystemVersion

        public init(memory: UInt64, chip: String, system: OperatingSystemVersion) {
            self.memory = memory
            self.chip = chip
            self.system = system
        }

        public static var current: Mac {
            var size = 0
            sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
            var bytes = [UInt8](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0)
            return Mac(memory: ProcessInfo.processInfo.physicalMemory, chip: String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self),
                       system: ProcessInfo.processInfo.operatingSystemVersion)
        }

        public var runsSplash: Bool {
            let old = ["M1", "M2"].contains { chip.split(separator: " ").contains(Substring($0)) }
            return memory >= minimumMemory && !old && (system.majorVersion, system.minorVersion) >= (26, 4)
        }
    }

    public static let requirement = "Splash needs an M3 or newer Mac with 32 GB of memory or more, and macOS 26.4 or later."

    public struct Companion: Equatable, Sendable {
        public struct File: Equatable, Sendable {
            public let name: String, bytes: UInt64, sha256: String
        }
        /// Where mlx-serve looks for it: `<HOME>/.mlx-serve/drafters/<repo>`.
        public let repo: String
        public let revision: String
        public let license: String
        /// Meta's usage policy applies too.
        public let metaPolicy: Bool
        public let files: [File]
        public var bytes: UInt64 { files.reduce(0) { $0 + $1.bytes } }

        public func url(_ file: File) -> String { "https://huggingface.co/\(repo)/resolve/\(revision)/\(file.name)" }

        init(_ repo: String, _ revision: String, license: String = "Apache-2.0", metaPolicy: Bool = false, config: (UInt64, String), weights: (UInt64, String)) {
            self.repo = repo
            self.revision = revision
            self.license = license
            self.metaPolicy = metaPolicy
            files = [File(name: "config.json", bytes: config.0, sha256: "sha256:" + config.1),
                     File(name: "model.safetensors", bytes: weights.0, sha256: "sha256:" + weights.1)]
        }
    }

    public static let qwen4 = Companion(
        "incoai/Qwen4-35B-A3B-DFlash2", "c57d1bbcaafd9d1f76926faeec721d46328d4272",
        config: (2072, "62812584d0cb5a1824a8141d7996cd546a97df952fe785a8e6e0c07e96a0801f"),
        weights: (790_326_328, "9b707b7f542bedc150929ccaa303f1d9a86214d9ea8dabdb24f09189373881a1"))
    public static let qwen38 = Companion(
        "incoai/Qwen3.8-27B-DFlash2", "d66211060e653c1629d7570274dc1460eff0a71f",
        config: (1239, "873e3556509b0da06e29654ba00d4944888d4b5e8a33afde25f7eb27d321e980"),
        weights: (3_848_817_896, "67fc76d68dc5a9415511a4f394ef744d67510cd20e93b37cc2cc7d28e4bab65c"))
    public static let qwen36 = Companion(
        "incoai/Qwen3.6-35B-A3B-DFlash2", "16e70c84c925519c27cbb3b5874709d081820ce6",
        config: (1291, "86d2e8e57e7c70bb867240708d00c0535ae9ed3c828dbdcb21584471c7bbce59"),
        weights: (1_052_513_456, "d1f16c0ff85afbe6166fabfae998af3ec16fa11da87da4391b5e0e0a7c796a4d"))
    public static let museGlimmer = Companion(
        "meta-models/Muse-Glimmer-1.5-30B-assistant", "f8417c127ef82fd30337acd210ea2a89c9f9f65c",
        metaPolicy: true,
        config: (1173, "95cc5118840ab82671bce4f68b05d670b27794a1c7eedc4fdfe15e39a404f92c"),
        weights: (5_544_328_424, "8efd4ed1bdafd9f0b606a58a5c6d7fe36ae56cc0b64989140a0c5f1a8cbeecfa"))
    public static let companions = [qwen4, qwen38, qwen36, museGlimmer]

    /// The companion for an MLX model folder, by the same `config.json` fields as mlx-serve 27.1.1
    /// (`src/engines/splash/families.zig`). Nil for every model Splash does not run.
    public static func companion(forModelAt folder: URL) -> Companion? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("config.json")),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // Sushi packs and drafts never run on Splash.
        guard !["expert_quant", "trunk_quant", "dflash_config", "target_layer_ids"].contains(where: { root[$0] != nil }) else { return nil }
        let text = root["text_config"] as? [String: Any] ?? root
        guard let type = (text["model_type"] ?? root["model_type"]) as? String else { return nil }
        let shape = ["hidden_size", "num_hidden_layers", "num_experts", "vocab_size"].map { (text[$0] as? NSNumber)?.intValue ?? 0 }
        switch (type.hasSuffix("_text") ? String(type.dropLast(5)) : type, shape) {
        case ("qwen4_moe", [2048, 40, 256, 248_320]), ("qwen4_exp", [2048, 40, 256, 248_320]): return qwen4
        case ("qwen3_5", _) where shape[0] == 5120 && shape[1] == 64 && shape[3] == 248_320: return qwen38
        case ("qwen3_5_moe", [2048, 40, 256, 248_320]): return qwen36
        case ("muse_glimmer", _) where shape[0] == 6656 && shape[1] == 52 && shape[3] == 202_048: return museGlimmer
        default: return nil
        }
    }

    /// Kept beside the models, so a models folder on another drive holds these too.
    public static func folder(_ companion: Companion, weights: URL) -> URL {
        weights.appendingPathComponent(".splash", isDirectory: true).appendingPathComponent(companion.repo, isDirectory: true)
    }

    /// A download moves the whole folder into place, so a folder is a complete one.
    public static func isInstalled(_ companion: Companion, weights: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder(companion, weights: weights).path)
    }

    /// Puts links to the downloaded companions where mlx-serve looks, and drops links to ones that are gone.
    public static func link(weights: URL, models: URL) throws {
        let files = FileManager.default
        let drafters = MLXServeLaunch.home(in: models).appendingPathComponent(".mlx-serve/drafters", isDirectory: true)
        for companion in companions {
            let link = drafters.appendingPathComponent(companion.repo), target = folder(companion, weights: weights)
            let current = try? files.destinationOfSymbolicLink(atPath: link.path)
            let installed = isInstalled(companion, weights: weights)
            if installed, current == target.path { continue }
            if current != nil { try files.removeItem(at: link) }
            guard installed, !files.fileExists(atPath: link.path) else { continue }
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try files.createSymbolicLink(at: link, withDestinationURL: target)
        }
    }
}

/// `noodle model splash --json`, which Settings reads.
public struct ModelSplashStatus: Codable, Equatable, Sendable {
    public struct Model: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let companion: String
        public let license: String
        public let metaPolicy: Bool
        public let bytes: UInt64
        public let ready: Bool

        public init(id: String, name: String, companion: String, license: String, metaPolicy: Bool = false, bytes: UInt64, ready: Bool) {
            self.id = id
            self.name = name
            self.companion = companion
            self.license = license
            self.metaPolicy = metaPolicy
            self.bytes = bytes
            self.ready = ready
        }
    }

    public let supported: Bool
    public let enabled: Bool
    /// Installed models that can run on Splash.
    public let models: [Model]

    public init(supported: Bool, enabled: Bool, models: [Model]) {
        self.supported = supported
        self.enabled = enabled
        self.models = models
    }
}
