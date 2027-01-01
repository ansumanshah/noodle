import Darwin
import Foundation
import NoodleCore
import NoodleModels

struct ModelRunner {
    let store: ModelStore
    let files = FileManager.default
    let footprint: @Sendable (Int32) -> UInt64?
    let runCommand: @Sendable (String, [String]) -> (code: Int32, out: String)

    init(store: ModelStore,
         footprint: @escaping @Sendable (Int32) -> UInt64? = ProcessMemory.groupFootprint,
         runCommand: @escaping @Sendable (String, [String]) -> (code: Int32, out: String) = { run($0, $1) }) {
        self.store = store
        self.footprint = footprint
        self.runCommand = runCommand
    }
    var sessionFile: URL { store.directory.appendingPathComponent("session.json") }
    var keyFile: URL { ModelAPIKey.keyFile(in: store.directory) }
    var headerFile: URL { ModelAPIKey.headerFile(in: store.directory) }
    var log: URL { store.directory.appendingPathComponent("runner.log") }

    func readSession() -> Session? {
        guard let data = try? Data(contentsOf: sessionFile) else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    func save(_ session: Session) throws {
        try writePrivate(JSONEncoder().encode(session), to: sessionFile)
    }

    func writePrivate(_ data: Data, to path: URL) throws {
        try data.write(to: path, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    func liveSession() -> Session? {
        guard let session = readSession(), session.process?.isLive == true else { return nil }
        return session
    }

    struct Record: Decodable {
        let id: String
        let loaded: Bool?
    }

    func request(_ path: String, session: Session, at baseURL: URL? = nil,
                 body: [String: Any]? = nil, timeout: Int = 10) throws -> Data {
        guard let url = (baseURL ?? session.baseURL)?.appendingPathComponent(path) else {
            throw CLIError("invalid model endpoint")
        }
        var arguments = ["--disable", "--noproxy", "*", "--fail-with-body", "--silent", "--show-error",
                         "--max-time", String(timeout), "--header", "@\(headerFile.path)"]
        if let body {
            arguments += ["--header", "Content-Type: application/json", "--data-binary",
                          String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)]
        }
        let result = runCommand("/usr/bin/curl", arguments + [url.absoluteString])
        let failure = { LocalModelMemoryRefusal.userMessage(for: result.out) ?? "model request failed: \(result.out.prefix(2048))" }
        if result.code != 0, LocalModelMemoryRefusal.contextDidNotFit(result.out) { throw ModelContextFailure() }
        guard result.code == 0 else { throw CLIError(failure()) }
        return Data(result.out.utf8)
    }

    func records(_ session: Session, at baseURL: URL? = nil, timeout: Int = 1) throws -> [Record] {
        struct Response: Decodable { let data: [Record] }
        return try JSONDecoder().decode(Response.self, from: request("models", session: session, at: baseURL, timeout: timeout)).data
    }

    /// `timeout` stays 1 s for polling; a caller about to use the endpoint waits longer, since a busy Mac can be slow to answer.
    func ready(_ session: Session, at baseURL: URL? = nil, timeout: Int = 1) -> Bool {
        // llama-server answers /health with 503 until its one model has loaded.
        if session.llamaServer == true {
            return (try? request("health", session: session, at: (baseURL ?? session.baseURL)?.deletingLastPathComponent(), timeout: timeout)) != nil
        }
        return (try? records(session, at: baseURL, timeout: timeout).contains { $0.id == MLXServeLaunch.modelID(session.model) }) == true
    }

    func preload(_ model: String, session: inout Session) throws {
        guard session.llamaServer != true else { return }
        session.footprintBeforeLoad = session.process.flatMap { self.footprint($0.pid) }
        _ = try request("models/rescan", session: session, body: [:])
        struct Response: Decodable { let model: Record }
        let data = try request("load-model", session: session,
                               body: ["model": MLXServeLaunch.modelID(model), "default": true], timeout: 180)
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.model.id == MLXServeLaunch.modelID(model), response.model.loaded == true else {
            throw CLIError("model \(model) did not finish loading")
        }
        session.unloadRestartNote = nil
    }

    func status() -> LocalModelStatus {
        guard var session = liveSession() else {
            // A runtime that gave up leaves its crash record behind.
            let crashed = readSession().flatMap { $0.lastCrash == nil ? nil : $0 }
            return LocalModelStatus(phase: .stopped, restarts: crashed?.restarts, lastCrash: crashed?.lastCrash)
        }
        let isReady = ready(session)
        // Polling status never creates a lease or starts the daemon. Cached names must still work.
        if !isReady || !ModelNameRoute.isEnabled(in: store.directory) || !namedRouteReady(session) {
            session.namedBaseURL = nil
        }
        let unloaded = session.memoryUnloadedLog.flatMap { $0 == logModified()?.timeIntervalSince1970 ? ModelMemoryGuard.message : nil }
        // mlx-serve's footprint holds its weights; llama-server's mapped weights are added, except after the guard unloaded them.
        let footprint = session.process.flatMap { self.footprint($0.pid) }
        let mapped = unloaded == nil ? session.mappedWeightBytes ?? 0 : 0
        if isReady, session.allOnGPUBytes != nil { session.allOnGPUBytes = memoryForAllOnGPU(session) }
        return session.status(isReady ? .ready : .starting, pinned: isPinned(session.model),
                              memoryNote: unloaded ?? session.unloadRestartNote ?? session.budgetNote,
                              residentBytes: footprint.map { $0 + mapped },
                              load: loading(session, ready: isReady))
    }

    /// Nil while the server does not say whether it is asleep, so no wrong figure is shown.
    private func memoryForAllOnGPU(_ session: Session) -> UInt64? {
        guard let base = URL(string: "http://\(session.host):\(session.port)"),
              let data = try? request("props", session: session, at: base, timeout: 2),
              let asleep = LlamaServer.isSleeping(props: data) else { return nil }
        // Also before it sleeps: llama.cpp lets go of the GPU part after a few idle minutes.
        let released = asleep || LlamaServer.mayHaveReleasedGPU(lastActivity: logModified(), now: Date())
        return released ? session.mappedWeightBytes.map(LlamaServer.memoryForAllOnGPU(asleepWithModelBytes:)) : session.allOnGPUBytes
    }

    /// llama-server is ready only once loaded. mlx-serve answers while it still loads, so its log decides.
    private func loading(_ session: Session, ready: Bool) -> LocalModelLoad? {
        guard session.llamaServer == true else { return LocalModelLoad.fromLog(logEnd()) }
        guard !ready, let url = session.baseURL?.deletingLastPathComponent().appendingPathComponent("models/sse") else { return nil }
        // An event stream never ends: curl replays the last event, times out, and its exit code says nothing.
        return LocalModelLoad.fromEvents(runCommand("/usr/bin/curl", ["--disable", "--noproxy", "*", "--silent", "--no-buffer",
                                                                      "--max-time", "0.3", "--header", "@\(headerFile.path)",
                                                                      url.absoluteString]).out)
    }

    /// The last 16 KB of the runtime log.
    func logEnd() -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 16_384 ? size - 16_384 : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    func isPinned(_ id: String) -> Bool { ModelPinSetting.isPinned(id, root: store.directory.deletingLastPathComponent()) }

    func endpoint() throws -> LocalModelEndpoint {
        guard liveSession() != nil else { throw CLIError("the model server is not ready") }
        return try store.withLock("launch") {
            guard var session = liveSession(), let url = session.baseURL, ready(session, timeout: 5) else {
                throw CLIError("the model server is not ready")
            }
            session = refreshNamedRoute(session)
            let apiKey = try String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .newlines)
            guard liveSession()?.id == session.id else {
                throw CLIError("the model server changed. Request the endpoint again.")
            }
            return LocalModelEndpoint(model: MLXServeLaunch.modelID(session.model), baseURL: url, workloadBaseURL: session.workloadBaseURL,
                                      apiKey: apiKey, backend: session.resolvedBackend, namedBaseURL: session.namedBaseURL)
        }
    }

    func namedRouteReady(_ session: Session) -> Bool {
        guard let lease = session.namedRoute, let url = session.namedBaseURL,
              url == lease.baseURL, ModelNameRoute.daemonIdentity() == lease.daemon else { return false }
        return ready(session, at: url)
    }

    /// Caller holds the launch lock, so stop/relaunch cannot change credentials or lease ownership.
    func refreshNamedRoute(_ original: Session) -> Session {
        var session = original
        var savedName = original.namedBaseURL
        session.namedBaseURL = nil
        guard ModelNameRoute.isEnabled(in: store.directory) else {
            if let lease = session.namedRoute { ModelNameRoute.unregister(lease) }
            session.namedRoute = nil
            if original.namedRoute != nil || original.namedBaseURL != nil { try? save(session) }
            return session
        }
        // The name route forwards to loopback; an explicit bridge listener binds only that interface.
        guard session.host == "127.0.0.1",
              let daemon = ModelNameRoute.daemonIdentity() else { return session }
        let existingRouteReady = session.namedRoute.map {
            $0.daemon == daemon && ready(session, at: $0.baseURL)
        } ?? false
        if !existingRouteReady {
            // A route can be removed while its runner remains live. Recreate only our lease.
            if let lease = session.namedRoute, lease.daemon == daemon {
                ModelNameRoute.unregister(lease)
            }
            session.namedRoute = ModelNameRoute.register(session, daemon: daemon)
            // Persist the exact lease before probing DNS, so stop can always release it.
            do {
                try save(session)
                savedName = nil
            } catch {
                if let lease = session.namedRoute { ModelNameRoute.unregister(lease) }
                session.namedRoute = nil
                return session
            }
        }
        if let lease = session.namedRoute, existingRouteReady || ready(session, at: lease.baseURL),
           ModelNameRoute.daemonIdentity() == lease.daemon {
            session.namedBaseURL = lease.baseURL
        }
        if session.namedBaseURL != savedName { try? save(session) }
        return session
    }

    func readyStatusWithName(_ original: Session) throws -> LocalModelStatus {
        try store.withLock("launch") {
            guard let session = liveSession(), session.id == original.id else {
                throw CLIError("the model server changed. Request its status again.")
            }
            return refreshNamedRoute(session).status(.ready)
        }
    }

    /// Start or reuse the selected model before entering CLI chat.
    func ensureRunning(_ model: String, keepAlive: LocalModelKeepAlive? = nil) throws {
        try store.withLock("operation") {
            _ = try (keepAlive ?? .default).idleEvictSeconds()
            if !files.fileExists(atPath: try store.path(for: model).path) { try store.pull(model) }
            let previous = liveSession()
            _ = try serve(model, host: previous?.host ?? "127.0.0.1", port: previous?.port ?? ModelBinding.defaultPort,
                          keepAlive: keepAlive ?? previous?.keepAlive)
        }
    }

    func chat(_ messages: [LocalModelChat.Message], model: String) throws -> String {
        let endpoint = try endpoint()
        // Read the private request through an open descriptor. curl receives neither the prompt nor the key in argv.
        let file = store.directory.appendingPathComponent(".prompt-\(UUID().uuidString)")
        defer { try? files.removeItem(at: file) }
        try writePrivate(LocalModelChat.body(model: MLXServeLaunch.modelID(model), messages: messages), to: file)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        try files.removeItem(at: file)
        let result = run("/usr/bin/curl", [
            "--disable", "--noproxy", "*", "--fail-with-body", "--silent", "--show-error", "--max-time", "120",
            "--header", "@\(headerFile.path)", "--header", "Content-Type: application/json", "--data-binary", "@-",
            endpoint.baseURL.appendingPathComponent("chat/completions").absoluteString,
        ], input: input)
        if result.code != 0, LocalModelMemoryRefusal.contextDidNotFit(result.out) {
            // An unloaded model came back while memory was short. `stepContextDown` fails at the smallest context, which ends this.
            let status = try store.withLock("operation") { try stepContextDown(model, keeping: nil) }
            if let tokens = status.contextTokens { err("Loaded \(model) with a smaller context (\(tokens) tokens), because memory was short.") }
            return try chat(messages, model: model)
        }
        if result.code != 0, let refusal = LocalModelMemoryRefusal.userMessage(for: result.out) {
            throw CLIError(refusal)
        }
        guard result.code == 0 else { throw CLIError("the model could not answer. Check that it is still serving and try a shorter prompt.") }
        return try LocalModelChat.reply(from: Data(result.out.utf8))
    }
}

extension ModelRunner {
    /// Footprint of the runner's process group and the time of its last log line, which every request writes. Nil when no runner is live.
    func memory() -> (resident: UInt64?, lastRequest: Date?)? {
        guard let pid = liveSession()?.process?.pid else { return nil }
        return (footprint(pid), (try? files.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date)
    }
}
