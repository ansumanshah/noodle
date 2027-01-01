import Foundation
import NoodleCore
import NoodleModels

extension ModelStore {
    func splashStatus(root: URL, mac: ModelSplash.Mac = .current) -> ModelSplashStatus {
        let models = list(includeCatalog: false).filter { $0.backend == .mlx }.compactMap { model -> ModelSplashStatus.Model? in
            guard let folder = try? path(for: model.id), let companion = ModelSplash.companion(forModelAt: folder) else { return nil }
            return .init(id: model.id, name: model.name, companion: companion.repo, license: companion.license, metaPolicy: companion.metaPolicy, bytes: companion.bytes,
                         ready: ModelSplash.isInstalled(companion, weights: weights))
        }
        return ModelSplashStatus(supported: mac.runsSplash, enabled: ModelSplash.enabled(root: root), models: models)
    }

    typealias SplashFetch = (String, URL, ModelSplash.Companion.File, (@Sendable (LocalModelPullProgress) -> Void)?) throws -> Void

    /// `fetch` is replaced in tests.
    func pullSplashCompanion(for id: String, report: (@Sendable (LocalModelPullProgress) -> Void)? = nil, fetch: SplashFetch? = nil) throws {
        let pinned: SplashFetch = { url, target, file, report in
            try download(url, to: target, sha256: file.sha256, totalBytes: file.bytes, report: report)
        }
        let fetch: SplashFetch = fetch ?? pinned
        guard let companion = ModelSplash.companion(forModelAt: try path(for: id)) else {
            throw CLIError("Splash does not run \(id). 'noodle model splash' lists the installed models it runs.")
        }
        let total = companion.bytes, target = ModelSplash.folder(companion, weights: weights)
        if !files.fileExists(atPath: target.path) {
            try requireWeightsFolder()
            // Its own folder and lock, not `stage`: this can take an hour, and other model commands clear that folder.
            let folder = weights.appendingPathComponent(".splash/.partial", isDirectory: true)
            try? files.removeItem(at: folder)
            defer { try? files.removeItem(at: folder) }
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            err("Downloading \(companion.repo) (\(total) bytes)\nLicense: \(companion.license)\(companion.metaPolicy ? ", with Meta's usage policy" : "")\n  https://huggingface.co/\(companion.repo)")
            var done: UInt64 = 0
            for file in companion.files {
                let offset = done
                let step: (@Sendable (LocalModelPullProgress) -> Void)? = report.map { report in
                    { @Sendable p in report(.init(phase: p.phase, receivedBytes: offset + p.receivedBytes, totalBytes: total)) }
                }
                try fetch(companion.url(file), folder.appendingPathComponent(file.name), file, step)
                done += file.bytes
            }
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try files.moveItem(at: folder, to: target)
        }
        report?(.init(phase: .installed, receivedBytes: total, totalBytes: total))
    }

    func removeSplashCompanion(for id: String) throws {
        guard let companion = ModelSplash.companion(forModelAt: try path(for: id)),
              ModelSplash.isInstalled(companion, weights: weights) else { throw CLIError("\(id) has no Splash companion to remove.") }
        try files.removeItem(at: ModelSplash.folder(companion, weights: weights))
        try ModelSplash.link(weights: weights, models: directory)
    }

    /// After a model was removed: drops its companion too, unless another installed model uses it.
    func removeSplashCompanion(_ companion: ModelSplash.Companion) throws {
        let used = list(includeCatalog: false).compactMap { try? path(for: $0.id) }.contains { ModelSplash.companion(forModelAt: $0) == companion }
        guard !used, ModelSplash.isInstalled(companion, weights: weights) else { return }
        try files.removeItem(at: ModelSplash.folder(companion, weights: weights))
        try ModelSplash.link(weights: weights, models: directory)
    }
}

/// `noodle model splash [on|off|get <model>|rm <model>|--json]`
func modelSplash(_ args: [String], store: ModelStore, root: URL, mac: ModelSplash.Mac = .current,
                 report: @escaping @Sendable (LocalModelPullProgress) -> Void) throws -> String? {
    let next = "It applies the next time a model starts."
    switch args {
    case ["off"]:
        try ModelSplash.set(false, root: root)
        return "Splash is off. \(next)"
    case ["on"]:
        guard mac.runsSplash else { throw CLIError(ModelSplash.requirement) }
        try ModelSplash.set(true, root: root)
        return "Splash is on. \(next)\n" + splashModels(store.splashStatus(root: root, mac: mac))
    case ["--json"]:
        return jsonLine(encoding: store.splashStatus(root: root, mac: mac))
    case []:
        let status = store.splashStatus(root: root, mac: mac)
        guard status.supported else { return "Off. \(ModelSplash.requirement)" }
        return (status.enabled ? "On\n" : "Off\n") + splashModels(status)
    case _ where args.first == "get" && (args.count == 2 || (args.count == 3 && args[2] == "--progress-json")):
        guard mac.runsSplash else { throw CLIError(ModelSplash.requirement) }
        try store.withLock("splash") { try store.pullSplashCompanion(for: args[1], report: args.count == 3 ? report : nil) }
        return args.count == 3 ? nil : "Installed. \(next)"
    case _ where args.first == "rm" && args.count == 2:
        try store.withLock("splash") { try store.removeSplashCompanion(for: args[1]) }
        return "Removed. \(args[1]) runs without Splash the next time it starts."
    default:
        throw CLIError.usage("use 'noodle model splash [on|off|get <model>|rm <model>|--json]'")
    }
}

private func splashModels(_ status: ModelSplashStatus) -> String {
    guard !status.models.isEmpty else {
        return "No installed model runs on Splash. It runs MLX versions of Qwen 4 35B, Qwen3.8 27B, Qwen3.6 35B and Muse Glimmer 1.5 30B."
    }
    return status.models.map { model in
        let size = ByteCountFormatter.string(fromByteCount: Int64(model.bytes), countStyle: .file)
        return model.ready ? "\(model.id): ready" : "\(model.id): needs a \(size) companion, 'noodle model splash get \(model.id)'"
    }.joined(separator: "\n")
}
