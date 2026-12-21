import Foundation

/// Reading weights inside another app's folder: nothing outside the folder is followed, and nothing is written.
extension ModelStore {
    /// Same rules as mlx-serve: settings.json downloadsFolder, else ~/.lmstudio/models.
    static func lmStudioRoot(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let home = env["HOME"] ?? NSHomeDirectory()
        var path = home + "/.lmstudio/models"
        if let data = FileManager.default.contents(atPath: home + "/.lmstudio/settings.json"),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let folder = json["downloadsFolder"] as? String, !folder.isEmpty {
            path = (folder as NSString).expandingTildeInPath
        }
        return existingDirectory(path)
    }

    /// Same order as huggingface_hub: HF_HUB_CACHE, HF_HOME/hub, XDG_CACHE_HOME/huggingface/hub, ~/.cache/huggingface/hub.
    static func huggingFaceRoot(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        func value(_ key: String) -> String? {
            guard let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            return (raw as NSString).expandingTildeInPath
        }
        let path: String
        if let hub = value("HF_HUB_CACHE") {
            path = hub
        } else if let home = value("HF_HOME") {
            path = home + "/hub"
        } else if let xdg = value("XDG_CACHE_HOME") {
            path = xdg + "/huggingface/hub"
        } else {
            path = (env["HOME"] ?? NSHomeDirectory()) + "/.cache/huggingface/hub"
        }
        return existingDirectory(path)
    }

    static func existingDirectory(_ path: String) -> URL? {
        // Touching another volume makes macOS ask for removable-volume access and blocks the scan until the user answers.
        // shortcut: caches on other volumes are skipped; add an opt-in setting if users ask to list them.
        if onOtherVolume(path) { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    }

    /// Follows symlinks with readlink only (never stats the target), so the check itself cannot trigger the prompt.
    static func onOtherVolume(_ path: String) -> Bool {
        let fm = FileManager.default
        var components: [String] = []
        var pending = (path as NSString).standardizingPath.split(separator: "/").map(String.init)
        var hops = 0
        while !pending.isEmpty {
            let next = pending.removeFirst()
            let candidate = "/" + (components + [next]).joined(separator: "/")
            if candidate.hasPrefix("/Volumes/") { return true }
            if hops < 32, let target = try? fm.destinationOfSymbolicLink(atPath: candidate) {
                hops += 1
                let absolute = target.hasPrefix("/") ? target : "/" + (components + [target]).joined(separator: "/")
                // Not standardizingPath here: it strips /private and would loop on /var -> private/var.
                pending = absolute.split(separator: "/").map(String.init).filter { $0 != "." } + pending
                components = []
            } else {
                components.append(next)
            }
        }
        return false
    }

    /// MLX weights carry `__metadata__.format == "mlx"` in the safetensors header; plain PyTorch exports do not.
    func isMLXWeights(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let lengthBytes = try? handle.read(upToCount: 8), lengthBytes.count == 8 else { return false }
        let length = lengthBytes.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard length > 0, length <= 1 << 20, let header = try? handle.read(upToCount: Int(length)), header.count == Int(length),
              let json = (try? JSONSerialization.jsonObject(with: header)) as? [String: Any] else { return false }
        return (json["__metadata__"] as? [String: Any])?["format"] as? String == "mlx"
    }

    func contained(_ url: URL, in root: URL) -> URL? {
        let real = url.resolvingSymlinksInPath()
        return real.path.hasPrefix(root.path + "/") ? real : nil
    }

    func externalGGUFSize(_ file: URL, within root: URL) -> UInt64? {
        guard let real = contained(file, in: root), (try? checkGGUF(real)) != nil,
              let size = try? real.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return UInt64(size)
    }

    /// Mirrors checkMLX, but follows symlinks that stay inside `root` (Hugging Face snapshots link into blobs/).
    func externalMLXSize(_ folder: URL, within root: URL) -> UInt64? {
        guard contained(folder, in: root) != nil else { return nil }
        let allowed = Set(["json", "safetensors", "txt", "model", "jinja", "tiktoken", "md"])
        var names = Set<String>()
        var firstWeights: URL?
        var total: UInt64 = 0
        for item in children(folder) where allowed.contains(item.pathExtension) || item.lastPathComponent == "LICENSE" {
            guard let real = contained(item, in: root),
                  let info = try? real.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true else { return nil }
            names.insert(item.lastPathComponent)
            if item.pathExtension == "safetensors", firstWeights == nil { firstWeights = real }
            total += UInt64(max(0, info.fileSize ?? 0))
        }
        func object(_ name: String) -> [String: Any]? {
            guard let real = contained(folder.appendingPathComponent(name), in: root),
                  let size = try? real.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 4 << 20,
                  let data = try? Data(contentsOf: real) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard names.contains("config.json"), names.contains("tokenizer.json") || names.contains("tokenizer.model"),
              let weights = firstWeights, isMLXWeights(weights),
              (object("config.json")?["model_type"] as? String)?.isEmpty == false else { return nil }
        if names.contains("model.safetensors.index.json") {
            guard let map = object("model.safetensors.index.json")?["weight_map"] as? [String: String], !map.isEmpty,
                  map.values.allSatisfy({ !$0.contains("/") && names.contains($0) }) else { return nil }
        }
        return total
    }
}
