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
    }

    static func llamaArguments(_ session: ModelRunner.Session, store: ModelStore) throws -> [String] {
        let memory = ProcessInfo.processInfo.physicalMemory
        let model = try store.path(for: session.model)
        guard let layers = LlamaServer.cpuMoELayers(physicalMemory: memory, availableMemory: ModelMemoryWatchdog.availableMemory(),
                                                    pressure: ModelMemoryWatchdog.pressureLevel(),
                                                    modelBytes: LlamaServer.gpuBytes(ofGGUF: model)) else {
            throw CLIError(LlamaServer.tooLittleMemory)
        }
        return LlamaServer.arguments(executable: session.executable, model: (url: model, alias: MLXServeLaunch.modelID(session.model)),
                                     endpoint: (host: session.host, port: session.port),
                                     keyFile: ModelAPIKey.keyFile(in: store.directory), cpuMoELayers: layers,
                                     idleSeconds: try ModelPinSetting.idleEvictSeconds(
                                        session.keepAlive ?? .default,
                                        pinned: ModelPinSetting.isPinned(session.model, root: store.directory.deletingLastPathComponent())),
                                     multiTokenPrediction: LlamaServer.multiTokenPrediction(physicalMemory: memory),
                                     network: ModelNetworkSetting.enabled(root: store.directory.deletingLastPathComponent()),
                                     physicalMemory: memory, architecture: LlamaServer.architecture(ofGGUF: model),
                                     parallel: ModelParallelSetting.saved(root: store.directory.deletingLastPathComponent()))
    }

    static func arguments(_ session: ModelRunner.Session, store: ModelStore, pinned: Bool = false) throws -> [String] {
        try prepareModels(store: store)
        return MLXServeLaunch.arguments(executable: session.executable, modelDirectories: MLXServeLaunch.modelDirectories(in: store.directory),
                                        endpoint: (host: session.host, port: session.port),
                                        idleEvictSeconds: try ModelPinSetting.idleEvictSeconds(session.keepAlive ?? .default, pinned: pinned),
                                        physicalMemory: ProcessInfo.processInfo.physicalMemory,
                                        network: ModelNetworkSetting.enabled(root: store.directory.deletingLastPathComponent()),
                                        backend: session.backend ?? .llamaCPP,
                                        freeDiskBytes: MLXServeLaunch.freeDiskBytes(at: MLXServeLaunch.cacheDirectory(in: store.directory)),
                                        parallel: ModelParallelSetting.saved(root: store.directory.deletingLastPathComponent()))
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
