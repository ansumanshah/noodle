import Darwin
import Foundation
import NoodleCore
import NoodleModels

struct ModelRunner {
    let store: ModelStore
    private let files = FileManager.default
    private var sessionFile: URL { store.directory.appendingPathComponent("session.json") }
    private var keyFile: URL { ModelAPIKey.keyFile(in: store.directory) }
    private var headerFile: URL { ModelAPIKey.headerFile(in: store.directory) }
    var log: URL { store.directory.appendingPathComponent("runner.log") }

    private func readSession() -> Session? {
        guard let data = try? Data(contentsOf: sessionFile) else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    private func save(_ session: Session) throws {
        try writePrivate(JSONEncoder().encode(session), to: sessionFile)
    }

    private func writePrivate(_ data: Data, to path: URL) throws {
        try data.write(to: path, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    private func liveSession() -> Session? {
        guard let session = readSession(), session.process?.isLive == true else { return nil }
        return session
    }

    private struct Record: Decodable {
        let id: String
        let loaded: Bool?
    }

    private func request(_ path: String, session: Session, at baseURL: URL? = nil,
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
        let result = run("/usr/bin/curl", arguments + [url.absoluteString])
        let failure = { LocalModelMemoryRefusal.userMessage(for: result.out) ?? "model request failed: \(result.out.prefix(2048))" }
        guard result.code == 0 else { throw CLIError(failure()) }
        return Data(result.out.utf8)
    }

    private func records(_ session: Session, at baseURL: URL? = nil, timeout: Int = 1) throws -> [Record] {
        struct Response: Decodable { let data: [Record] }
        return try JSONDecoder().decode(Response.self, from: request("models", session: session, at: baseURL, timeout: timeout)).data
    }

    /// `timeout` stays 1 s for polling; a caller about to use the endpoint waits longer, since a busy Mac can be slow to answer.
    private func ready(_ session: Session, at baseURL: URL? = nil, timeout: Int = 1) -> Bool {
        // llama-server answers /health with 503 until its one model has loaded.
        if session.llamaServer == true {
            return (try? request("health", session: session, at: (baseURL ?? session.baseURL)?.deletingLastPathComponent(), timeout: timeout)) != nil
        }
        return (try? records(session, at: baseURL, timeout: timeout).contains { $0.id == MLXServeLaunch.modelID(session.model) }) == true
    }

    private func preload(_ model: String, session: Session) throws {
        guard session.llamaServer != true else { return }
        _ = try request("models/rescan", session: session, body: [:])
        struct Response: Decodable { let model: Record }
        let data = try request("load-model", session: session,
                               body: ["model": MLXServeLaunch.modelID(model), "default": true], timeout: 180)
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.model.id == MLXServeLaunch.modelID(model), response.model.loaded == true else {
            throw CLIError("model \(model) did not finish loading")
        }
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
        return session.status(isReady ? .ready : .starting, pinned: isPinned(session.model), memoryNote: unloaded)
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

    private func namedRouteReady(_ session: Session) -> Bool {
        guard let lease = session.namedRoute, let url = session.namedBaseURL,
              url == lease.baseURL, ModelNameRoute.daemonIdentity() == lease.daemon else { return false }
        return ready(session, at: url)
    }

    /// Caller holds the launch lock, so stop/relaunch cannot change credentials or lease ownership.
    private func refreshNamedRoute(_ original: Session) -> Session {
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
            }
            catch {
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

    private func readyStatusWithName(_ original: Session) throws -> LocalModelStatus {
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
        if result.code != 0, let refusal = LocalModelMemoryRefusal.userMessage(for: result.out) {
            throw CLIError(refusal)
        }
        guard result.code == 0 else { throw CLIError("the model could not answer. Check that it is still serving and try a shorter prompt.") }
        return try LocalModelChat.reply(from: Data(result.out.utf8))
    }

    func serve(_ model: String, host: String, port: Int, keepAlive: LocalModelKeepAlive? = nil) throws -> LocalModelStatus {
        let modelFile = try store.path(for: model)
        guard files.fileExists(atPath: modelFile.path) else {
            throw CLIError("model \(model) is not installed. Pull or import it first.")
        }
        try store.checkWeights(modelFile)
        let backend = try store.backend(for: model)
        let llama = LlamaServer.handles(modelFile)
        if llama, LlamaServer.cpuMoELayers(physicalMemory: ProcessInfo.processInfo.physicalMemory) == nil {
            throw CLIError(LlamaServer.tooLittleMemory)
        }
        // llama-server holds one model per process, so a change of engine or llama.cpp model starts a fresh one.
        if let current = liveSession(), (current.llamaServer == true) != llama || (llama && current.model != model) {
            try stop(allModels: true)
        }
        let launchKeepAlive = ModelKeepAliveSetting.effective(explicit: keepAlive, root: store.directory.deletingLastPathComponent())
        _ = try launchKeepAlive.idleEvictSeconds()
        let launchSeconds: TimeInterval = 180
        let sameEngine = { (other: Session) in (other.llamaServer == true) == llama && (!llama || other.model == model) }
        let (session, created) = try store.withLock("launch") { () -> (Session, Bool) in
            // A saved session without a process is a launch in flight when it is recent. One for the other engine
            // is replaced; its launch child then finds its request no longer current.
            var existing = liveSession()
            if existing == nil { reapOrphan(readSession(), termSeconds: 10) }
            if existing == nil, let pending = readSession(), pending.process == nil, let at = pending.created,
               Date().timeIntervalSince(at) < launchSeconds, sameEngine(pending) { existing = pending }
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
            config.llamaServer = llama ? true : nil
            config.keepAlive = launchKeepAlive
            try ModelAPIKey.current(in: store.directory)
            try writePrivate(Data(), to: log)
            try save(config)
            return (config, true)
        }

        if created {
            let child = Process()
            child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: selfDirectory() + "/noodle")
            child.arguments = ["model", "_exec", session.id]
            child.standardInput = FileHandle.nullDevice
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            child.standardOutput = output
            child.standardError = output
            try child.run()
            let deadline = Date().addingTimeInterval(launchSeconds)
            while child.isRunning, Date() < deadline {
                if let current = liveSession(), current.id == session.id, ready(current) {
                    do {
                        try store.withLock("launch") { try preload(model, session: current) }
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
        guard waitFor({ ready(session) }, seconds: launchSeconds) else {
            throw CLIError("model server is not ready. See 'noodle model logs'.")
        }
        return try store.withLock("launch") {
            guard var current = liveSession(), current.id == session.id else {
                throw CLIError("the model server changed while loading")
            }
            if current.llamaServer != true { try ModelMLXRuntime.prepareModels(store: store) }
            try preload(model, session: current)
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
                        try preload(session.model, session: session)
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
        _ = try serve(session.model, host: session.host, port: session.port, keepAlive: session.keepAlive)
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

    /// Stays alive as the runtime's parent (same process group, so Stop still reaches both) and restarts it
    /// when it exits without a stop request, once it has answered at least once.
    private func supervise(_ session: Session, arguments: [String]) throws {
        for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
            signal(signalNumber) { _ in
                runnerStopping = true
                if runnerChild > 0 { kill(runnerChild, SIGTERM) }
            }
        }
        // The environment hook lets tests use short backoff.
        var policy = MLXServeCrashPolicy(baseDelay: env["NOODLE_MODEL_RESTART_BASE_DELAY"].flatMap(Double.init) ?? 1)
        let watch = RunnerWatch()
        while !runnerStopping {
            // posix_spawn keeps the child in this process group; Foundation's Process starts its own.
            let argv = arguments.map { strdup($0) } + [nil]
            defer { for argument in argv { free(argument) } }
            var childPID: pid_t = 0
            let spawned = posix_spawn(&childPID, arguments[0], nil, nil, argv, environ)
            guard spawned == 0 else {
                fail(session.id, "could not start the model runtime: \(String(cString: strerror(spawned)))")
                throw CLIError("could not start the model runtime")
            }
            runnerChild = childPID
            if runnerStopping { kill(childPID, SIGTERM) }
            let generation = watch.next()
            nonisolated(unsafe) let runner = self
            Thread.detachNewThread { runner.afterStart(session.id, generation: generation, watch: watch) }
            let child = childPID
            Thread.detachNewThread { runner.watchMemory(session, child: child, generation: generation, watch: watch) }
            var waitStatus: Int32 = 0
            while waitpid(childPID, &waitStatus, 0) < 0, errno == EINTR {}
            runnerChild = 0
            guard !runnerStopping, readSession()?.id == session.id else { return }
            let status = waitStatus & 0x7f == 0 ? "exit \((waitStatus >> 8) & 0xff)" : "signal \(waitStatus & 0x7f)"
            guard watch.everReady else {
                fail(session.id, "the model runtime exited (\(status)) before it answered")
                return
            }
            guard case .restart(let delay) = policy.recordCrash(at: Date()) else {
                recordCrash(session.id, restarting: false)
                err("model runtime keeps crashing; giving up")
                return
            }
            recordCrash(session.id, restarting: true)
            err("model runtime exited (\(status)); restarting in \(delay)s")
            let end = Date().addingTimeInterval(delay)
            while Date() < end, !runnerStopping, readSession()?.id == session.id { Thread.sleep(forTimeInterval: 0.1) }
        }
    }

    func launch(_ id: String) throws {
        let (session, arguments) = try store.withLock("launch") { () -> (Session, [String]) in
            guard var session = readSession(), session.id == id, session.process == nil,
                  let identity = ProcessIdentity.read(getpid()) else {
                throw CLIError("the model launch request is no longer current")
            }
            if session.host != "127.0.0.1" { try ModelBinding.requireVMBridge(session.host) }
            let weights = try store.path(for: session.model)
            try store.checkWeights(weights)
            guard getpgrp() == getpid() || setpgid(0, 0) == 0 else { throw modelPOSIXError() }
            session.process = identity
            session.ownsProcessGroup = true
            try save(session)
            let key = try String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .newlines)
            let arguments = session.llamaServer == true ? try ModelMLXRuntime.llamaArguments(session, store: store)
                : try ModelMLXRuntime.arguments(executable: session.executable, host: session.host, port: session.port,
                                                keepAlive: session.keepAlive ?? .default,
                                                backend: session.backend ?? .llamaCPP, store: store,
                                                pinned: isPinned(session.model))
            // The runtime retains this pid after exec. The Mac loopback relay refuses its owned port.
            NoodleOwnedPorts.shared.claim(session.port, forProcess: getpid())
            try ModelMLXRuntime.applyEnvironment(key: key, store: store)
            return (session, arguments)
        }
        try supervise(session, arguments: arguments)
    }
}

// Set from the signal handler; the supervisor is the only user.
nonisolated(unsafe) private var runnerStopping = false
nonisolated(unsafe) private var runnerChild: pid_t = 0

/// Which runtime start is current, and whether any start has answered yet. Shared with the watcher threads.
private final class RunnerWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var answered = false
    var generation: Int { lock.withLock { current } }
    var everReady: Bool { lock.withLock { answered } }
    func next() -> Int { lock.withLock { current += 1; return current } }
    func markReady() { lock.withLock { answered = true } }
}

extension ModelRunner {
    /// Marks the runtime ready and, after a restart, reloads the selected model. A newer generation retires this thread.
    fileprivate func afterStart(_ id: String, generation: Int, watch: RunnerWatch) {
        let stale = { watch.generation != generation || runnerStopping }
        let answered = waitFor({ stale() || (readSession().map { ready($0) } ?? false) }, seconds: 180)
        guard !stale() else { return }
        guard answered else { return fail(id, "the restarted model runtime did not become ready") }
        watch.markReady()
        guard generation > 1 else { return }
        do {
            try store.withLock("launch") {
                guard !stale(), let session = liveSession(), session.id == id else { return }
                try preload(session.model, session: session)
            }
        } catch { fail(id, "reloading the model after a restart failed: \(error.localizedDescription)") }
    }

    fileprivate func fail(_ id: String, _ note: String) {
        err(note)
        recordCrash(id, note: note, restarting: false)
    }

    /// Polls memory pressure once a second while this runtime runs. An idle mlx-serve model is unloaded before the Mac
    /// swaps (`ModelMemoryGuard`); a busy one, or any llama-server, is stopped only when pressure stays critical or swap
    /// balloons (`ModelMemoryWatchdog`).
    /// While no model is loaded (idle eviction or a guard unload) it waits, with no wakeups, for the next log write.
    fileprivate func watchMemory(_ session: Session, child: pid_t, generation: Int, watch: RunnerWatch) {
        let root = store.directory.deletingLastPathComponent()
        let idleSeconds = try? ModelPinSetting.idleEvictSeconds(session.keepAlive ?? .default, pinned: isPinned(session.model))
        var watchdog = ModelMemoryWatchdog(startSwap: ModelMemoryWatchdog.swapUsed())
        var baseline = ModelMemoryGuard.SwapBaseline(swap: ModelMemoryWatchdog.swapUsed(), now: Date())
        var logOffset: UInt64 = 0
        var unloadedLog: Date?
        while watch.generation == generation, !runnerStopping, runnerChild == child {
            let lastActivity = logModified()
            if !ModelMemoryWatchdog.mayBeLoaded(lastActivity: lastActivity, idleSeconds: idleSeconds, now: Date())
                || (unloadedLog != nil && unloadedLog == lastActivity) {
                waitForLogWrite(since: lastActivity)
                // Swap other apps grew while the model was unloaded is not this load's doing.
                watchdog = ModelMemoryWatchdog(startSwap: ModelMemoryWatchdog.swapUsed())
                baseline = ModelMemoryGuard.SwapBaseline(swap: ModelMemoryWatchdog.swapUsed(), now: Date())
                unloadedLog = nil
                continue
            }
            Thread.sleep(forTimeInterval: 1)
            guard watch.generation == generation, !runnerStopping, runnerChild == child else { continue }
            let level = ModelMemoryWatchdog.pressureLevel(), swap = ModelMemoryWatchdog.swapUsed()
            baseline.update(swapUsed: swap, newLog: logAppended(since: &logOffset), now: Date())
            let name = store.list(includeCatalog: false).first { $0.id == session.model }?.name ?? session.model
            // llama-server sleeps by itself (--sleep-idle-seconds) and has no in-place unload, so only mlx-serve is guarded.
            if session.llamaServer != true,
               ModelMemoryGuard.shouldUnload(level: level, swapUsed: swap, baselineSwap: baseline.swap,
                                             pinned: ModelPinSetting.isPinned(session.model, root: root),
                                             busy: { !isIdle(session) }),
               (try? request("unload-model", session: session, body: ["model": MLXServeLaunch.modelID(session.model)],
                             timeout: 30)) != nil {
                err("\(ModelMemoryGuard.message) (\(name): memory pressure \(level), swap \(swap >> 20) MB)")
                // Let the server write its own unload line first, or that line would look like a new request.
                Thread.sleep(forTimeInterval: 1)
                unloadedLog = logModified()
                recordCrash(session.id, restarting: false, unloadedLog: unloadedLog?.timeIntervalSince1970)
                continue
            }
            guard watchdog.shouldStop(level: level, swapUsed: swap, now: Date()) else { continue }
            stopForMemory(session, child: child, note: ModelMemoryWatchdog.message(model: name))
            return
        }
    }

    /// mlx-serve's own request gauges. Unreachable, disabled or unreadable counts as busy.
    private func isIdle(_ session: Session) -> Bool {
        guard let base = URL(string: "http://\(session.host):\(session.port)"),
              let data = try? request("metrics.json", session: session, at: base, timeout: 3) else { return false }
        return ModelMemoryGuard.isIdle(metrics: data)
    }

    private func stopForMemory(_ session: Session, child: pid_t, note: String) {
        err(note)
        recordCrash(session.id, note: note, restarting: false)
        runnerStopping = true
        kill(child, SIGTERM)
        // Memory is short, so a server that ignores SIGTERM does not get a minute.
        Thread.sleep(forTimeInterval: 5)
        if runnerChild == child { kill(child, SIGKILL) }
    }

    /// What the runtime logged since `offset` (at most the last 16 KB), moving `offset` to the end.
    private func logAppended(since offset: inout UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let from = max(offset <= size ? offset : 0, size > 16_384 ? size - 16_384 : 0)
        offset = size
        try? handle.seek(toOffset: from)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    /// The last ~20 lines of the runtime log, read from the file's tail.
    private func logTail(lines count: Int = 20) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 16_384 ? size - 16_384 : 0)
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: true).suffix(count).joined(separator: "\n")
    }

    /// The runtime outlives a SIGKILLed supervisor and keeps its port. The recorded process group still names it.
    /// Never blocks on the lock: a Stop in progress holds it for up to a minute while it waits for this process.
    /// A Stop signals this process first, so the short retry only outlasts brief holders like status and endpoint.
    private func recordCrash(_ id: String, note: String? = nil, restarting: Bool, unloadedLog: Double? = nil) {
        guard !runnerStopping else { return }
        let detail = unloadedLog != nil ? "" : ([note].compactMap { $0 } + [logTail()]).joined(separator: "\n")
        let fd = open(store.directory.appendingPathComponent("launch.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var attempts = 0
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            attempts += 1
            guard attempts < 30, !runnerStopping else { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard var session = readSession(), session.id == id else { return }
        if let unloadedLog { session.memoryUnloadedLog = unloadedLog; try? save(session); return }
        if restarting { session.restarts = (session.restarts ?? 0) + 1 }
        session.lastCrash = detail
        try? save(session)
    }

    private func logModified() -> Date? { (try? files.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date }

    private func waitForLogWrite(since: Date?) {
        let fd = open(log.path, O_EVTONLY)
        guard fd >= 0 else { return Thread.sleep(forTimeInterval: 1) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .global())
        let written = DispatchSemaphore(value: 0)
        source.setEventHandler { written.signal() }
        source.setCancelHandler { close(fd) }
        source.resume()
        // A write between the caller's check and resume() would otherwise be missed.
        if logModified() == since { written.wait() }
        source.cancel()
    }
}

extension ModelRunner {
    /// Footprint of the runner's process group and the time of its last log line, which every request writes. Nil when no runner is live.
    func memory() -> (resident: UInt64?, lastRequest: Date?)? {
        guard let pid = liveSession()?.process?.pid else { return nil }
        return (processGroupFootprint(pid), (try? files.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date)
    }
}
