import Darwin
import Foundation
import NoodleModels

/// First-use download and launch of the engine for GGUF and MLX models, and of llama.cpp for the few it cannot run.
enum ModelMLXRuntime {
    static func executable(store: ModelStore, pin: MLXServeRuntime.Pin = MLXServeRuntime.pin) throws -> URL {
        if let binary = MLXServeRuntime.executable(in: store.directory, pin: pin) {
            MLXServeRuntime.removeSuperseded(in: store.directory, keeping: pin)
            return binary
        }
        do {
            return try store.stage { staging in
                let archive = staging.appendingPathComponent(pin.folder + ".tar.gz")
                err("Downloading \(pin.label) (\(pin.size) bytes)")
                try store.download(pin.url, to: archive, sha256: pin.sha256, totalBytes: pin.size)
                return try MLXServeRuntime.install(archive: archive, into: store.directory, pin: pin)
            }
        } catch {
            throw MLXServeRuntime.downloadFailure(pin, error.localizedDescription)
        }
    }

    static func prepareModels(store: ModelStore) throws {
        for folder in MLXServeLaunch.modelDirectories(in: store.directory) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // A borrowed model that was deleted leaves a dangling link behind.
        let enumerators = MLXServeLaunch.modelDirectories(in: store.directory)
            .compactMap { FileManager.default.enumerator(at: $0, includingPropertiesForKeys: nil) }
        for case let url as URL in enumerators.joined()
        where (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil && !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        for model in store.list(includeCatalog: false) {
            _ = try MLXServeLaunch.modelLink(id: model.id, weights: store.path(for: model.id), in: store.directory)
        }
        try ModelSplash.link(weights: store.weights, models: store.directory)
    }

    /// Also returns how many layers have experts, the mapped weight bytes and the memory for a start all on the GPU, for status.
    static func llamaArguments(_ session: ModelRunner.Session, store: ModelStore) throws
        -> (arguments: [String], expertLayers: Int, weightBytes: UInt64, allOnGPUBytes: UInt64?) {
        let memory = ProcessInfo.processInfo.physicalMemory
        let model = try store.path(for: session.model)
        let experts = LlamaServer.expertBytes(ofGGUF: model)
        let projector = LlamaServer.projector(beside: model)
        let projectorBytes = projector.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
        let weights = LlamaServer.gpuBytes(ofGGUF: model) + UInt64(projectorBytes)
        // A dense GGUF sent here for its cache has no experts, so the Mac size that gates the big models does not apply.
        guard let layers = LlamaServer.cpuMoELayers(physicalMemory: memory, availableMemory: ModelMemoryWatchdog.availableMemory(),
                                                    pressure: ModelMemoryWatchdog.pressureLevel(),
                                                    modelBytes: weights,
                                                    expertBytes: experts) ?? (LlamaServer.needsLargeMac(model) ? nil : 0) else {
            throw CLIError(LlamaServer.tooLittleMemory)
        }
        // Dory runs a separate build without the flag, and a voice model's prompts are unmeasured.
        let diskCache = LlamaServer.architecture(ofGGUF: model) == "dory2" || projector != nil
            ? [] : ModelPromptCache.llamaArguments(in: store.directory)
        return (LlamaServer.arguments(executable: session.executable, model: (url: model, alias: MLXServeLaunch.modelID(session.model)),
                                     endpoint: (host: session.host, port: session.port),
                                     keyFile: ModelAPIKey.keyFile(in: store.directory), cpuMoELayers: layers,
                                     idleSeconds: try ModelPinSetting.idleEvictSeconds(
                                        session.keepAlive ?? .default,
                                        pinned: ModelPinSetting.isPinned(session.model, root: store.directory.deletingLastPathComponent())),
                                     multiTokenPrediction: projector == nil && LlamaServer.multiTokenPrediction(physicalMemory: memory, architecture: LlamaServer.architecture(ofGGUF: model)),
                                     network: ModelNetworkSetting.enabled(root: store.directory.deletingLastPathComponent()),
                                     physicalMemory: memory, architecture: LlamaServer.architecture(ofGGUF: model),
                                     parallel: ModelParallelSetting.saved(root: store.directory.deletingLastPathComponent()),
                                     kvBytesPerToken: LlamaServer.kvBytesPerToken(ofGGUF: model),
                                     contextTokens: session.contextTokens, projector: projector, diskCache: diskCache),
                experts.count, weights,
                LlamaServer.memoryForAllOnGPU(physicalMemory: memory, modelBytes: weights, expertBytes: experts, cpuLayers: layers))
    }

    /// The integer after `flag` in a launch argv.
    static func value(of flag: String, in arguments: [String]) -> Int? {
        arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil }
    }

    static func arguments(_ session: ModelRunner.Session, store: ModelStore, pinned: Bool = false) throws -> [String] {
        try prepareModels(store: store)
        let total = ProcessInfo.processInfo.physicalMemory
        return MLXServeLaunch.arguments(executable: session.executable, modelDirectories: MLXServeLaunch.modelDirectories(in: store.directory),
                                        endpoint: (host: session.host, port: session.port),
                                        idleEvictSeconds: try ModelPinSetting.idleEvictSeconds(session.keepAlive ?? .default, pinned: pinned),
                                        physicalMemory: total,
                                        network: ModelNetworkSetting.enabled(root: store.directory.deletingLastPathComponent()),
                                        backend: session.backend ?? .llamaCPP,
                                        freeDiskBytes: MLXServeLaunch.freeDiskBytes(at: MLXServeLaunch.cacheDirectory(in: store.directory)),
                                        parallel: ModelParallelSetting.saved(root: store.directory.deletingLastPathComponent()),
                                        contextTokens: session.contextTokens,
                                        // Never above the GPU working set, the runtime's own default cap.
                                        maxResidentBytes: modelBudgetEnforced
                                            ? min(ModelMemoryBudget.bytes(totalMemory: total), total / 3 * 2) : nil,
                                        splash: ModelSplash.Mac.current.runsSplash
                                            && ModelSplash.enabled(root: store.directory.deletingLastPathComponent()))
    }

    /// Call right before exec, after anything in this process has read the real HOME.
    static func applyEnvironment(key: String, store: ModelStore) throws {
        let variables = try MLXServeLaunch.environment(models: store.directory, key: key)
        for name in env.keys where variables.clearPrefixes.contains(where: { name.hasPrefix($0) }) { unsetenv(name) }
        for (name, value) in variables.set {
            guard setenv(name, value, 1) == 0 else { throw modelPOSIXError() }
        }
    }
}
