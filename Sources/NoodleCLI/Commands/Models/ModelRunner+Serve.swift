import Darwin
import Foundation
import NoodleCore
import NoodleModels

extension ModelRunner {
    func serve(_ model: String, host: String, port: Int, keepAlive: LocalModelKeepAlive? = nil,
               checkBudget: Bool = true) throws -> LocalModelStatus {
        let modelFile = try store.path(for: model)
        guard files.fileExists(atPath: modelFile.path) else {
            throw CLIError("model \(model) is not installed. Pull or import it first.")
        }
        try store.checkWeights(modelFile)
        let backend = try store.backend(for: model)
        let llama = LlamaServer.handles(modelFile)
        if llama, LlamaServer.needsLargeMac(modelFile), LlamaServer.cpuMoELayers(physicalMemory: ProcessInfo.processInfo.physicalMemory) == nil {
            throw CLIError(LlamaServer.tooLittleMemory)
        }
        let loaded = liveSession().map { $0.model == model } == true
        let smallContext = checkBudget && !loaded ? try budgetContext(for: model, llama: llama) : nil
        // llama-server holds one model per process, so a change of engine or llama.cpp model starts a fresh one.
        if let current = liveSession(), (current.llamaServer == true) != llama || (llama && current.model != model) {
            try stop(allModels: true)
        }
        let launchKeepAlive = ModelKeepAliveSetting.effective(explicit: keepAlive, root: store.directory.deletingLastPathComponent())
        _ = try launchKeepAlive.idleEvictSeconds()
        let sameEngine = { (other: Session) in (other.llamaServer == true) == llama && (!llama || other.model == model) }
        let (session, created) = try store.withLock("launch") { () -> (Session, Bool) in
            // A saved session without a process is a launch in flight when it is recent. One for the other engine
            // is replaced; its launch child then finds its request no longer current.
            var existing = liveSession()
            if existing == nil { reapOrphan(readSession(), termSeconds: 10) }
            if existing == nil, let pending = readSession(), pending.process == nil, let at = pending.created,
               Date().timeIntervalSince(at) < Self.launchSeconds, sameEngine(pending) { existing = pending }
            if let current = existing {
                // A launch of the other engine registered after the stop above.
                guard sameEngine(current) else { throw CLIError("another model is starting. Try again in a moment.") }
                guard current.host == host, current.port == port else {
                    throw CLIError("the model server is already running. Stop it before changing its address.")
                }
                if let keepAlive, keepAlive != (current.keepAlive ?? .default) {
                    throw CLIError("model \(model) is already running with a different keep-alive. Use 'noodle model stop' explicitly before changing its policy.")
                }
                return (current, false)
            }
            var config = Session(id: UUID().uuidString, model: model, host: host, port: port,
                                 executable: try ModelMLXRuntime.executable(store: store, pin: llama ? LlamaServer.pin : MLXServeRuntime.pin).path,
                                 backend: backend)
            config.created = Date()
            config.contextTokens = smallContext
            config.llamaServer = llama ? true : nil
            config.keepAlive = launchKeepAlive
            try ModelAPIKey.current(in: store.directory)
            try writePrivate(Data(), to: log)
            try save(config)
            return (config, true)
        }

        if created { return try spawnRuntime(session, model: model) }
        return try attachRunning(session, model: model, backend: backend)
    }

    /// How long a launch may take, and how recent a launch in flight must be to be joined.
    private static let launchSeconds: TimeInterval = 180

    /// Starts the supervisor child and waits for the runtime it launches to answer.
    private func spawnRuntime(_ session: Session, model: String) throws -> LocalModelStatus {
        let child = Process()
        child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: selfDirectory() + "/noodle")
        child.arguments = ["model", "_exec", session.id]
        child.standardInput = FileHandle.nullDevice
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        child.standardOutput = output
        child.standardError = output
        try child.run()
        let deadline = Date().addingTimeInterval(Self.launchSeconds)
        while child.isRunning, Date() < deadline {
            if let current = liveSession(), current.id == session.id, ready(current) {
                do {
                    try store.withLock("launch") {
                        guard var live = liveSession(), live.id == current.id else { return }
                        try preload(model, session: &live)
                        try save(live)
                    }
                    return try readyStatusWithName(current)
                } catch {
                    try? stop(onlyID: session.id)
                    throw error
                }
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        try? stop(onlyID: session.id)
        throw CLIError("model server did not become ready. See 'noodle model logs'.")
    }

    /// Joins a runtime another launch started, waits for it and switches it to `model`.
    private func attachRunning(_ session: Session, model: String, backend: LocalModelBackend?) throws -> LocalModelStatus {
        guard waitFor({ ready(session) }, seconds: Self.launchSeconds) else {
            throw CLIError("model server is not ready. See 'noodle model logs'.")
        }
        return try store.withLock("launch") {
            guard var current = liveSession(), current.id == session.id else {
                throw CLIError("the model server changed while loading")
            }
            if current.llamaServer != true { try ModelMLXRuntime.prepareModels(store: store) }
            try preload(model, session: &current)
            current.model = model
            current.backend = backend
            try save(current)
            return refreshNamedRoute(current).status(.ready)
        }
    }

    func refreshModels() throws {
        try store.withLock("launch") {
            guard let session = liveSession(), session.llamaServer != true else { return }
            try ModelMLXRuntime.prepareModels(store: store)
            _ = try request("models/rescan", session: session, body: [:])
        }
    }

    func stop(onlyID: String? = nil, allModels: Bool = false) throws {
        try store.withLock("launch") {
            let recorded = readSession()
            if let onlyID, recorded?.id != onlyID { return }
            if liveSession() == nil { reapOrphan(recorded, termSeconds: 10) }
            if var session = liveSession(), let process = session.process {
                if onlyID == nil && !allModels && session.llamaServer != true {
                    _ = try request("unload-model", session: session, body: ["model": MLXServeLaunch.modelID(session.model)], timeout: 180)
                    let stopped = MLXServeLaunch.modelID(session.model)
                    if let next = try records(session).first(where: { $0.loaded == true && $0.id != stopped }) {
                        let local = store.list(includeCatalog: false).first { MLXServeLaunch.modelID($0.id) == next.id }
                        session.model = local?.id ?? next.id
                        session.backend = local?.backend
                        try preload(session.model, session: &session)
                        try save(session)
                        return
                    }
                }
                let target = session.ownsProcessGroup == true ? -process.pid : process.pid
                if kill(target, SIGTERM) != 0, errno != ESRCH { throw modelPOSIXError() }
                let gone: () -> Bool = { !process.isLive && (target > 0 || kill(target, 0) != 0) }
                if !waitFor(gone, seconds: 60) {
                    // A hung runtime ignores SIGTERM; escalate so Stop always works.
                    _ = kill(target, SIGKILL)
                }
                guard waitFor(gone, seconds: 5) else {
                    throw CLIError("model server is still stopping. Retry 'noodle model stop'.")
                }
            }
            if let lease = recorded?.namedRoute { ModelNameRoute.unregister(lease) }
            // The key outlives the server so other devices keep working across restarts.
            if files.fileExists(atPath: sessionFile.path) { try files.removeItem(at: sessionFile) }
        }
    }

    /// Restarts a running server with its model, address and keep-alive so a new key or network setting applies.
    /// Returns false when nothing was running. Caller holds the operation lock.
    @discardableResult
    func restart() throws -> Bool {
        guard let session = liveSession() else { return false }
        try stop(allModels: true)
        _ = try serve(session.model, host: session.host, port: session.port, keepAlive: session.keepAlive, checkBudget: false)
        return true
    }

    func remove(_ model: String) throws {
        try store.withLock("launch") {
            if let session = liveSession() {
                let inUse: Bool
                if session.model == model { inUse = true } else {
                    inUse = try records(session).contains { $0.id == MLXServeLaunch.modelID(model) && $0.loaded == true }
                }
                guard !inUse else { throw CLIError("stop \(model) before removing its weights") }
            }
            try store.remove(model)
            let folder = MLXServeLaunch.modelDirectories(in: store.directory)[model.hasPrefix("hf.co/") ? 1 : 0]
            let link = folder.appendingPathComponent(MLXServeLaunch.modelID(model))
            try? files.removeItem(at: link)
        }
    }
}
