import Darwin
import Foundation
import NoodleCore
import NoodleModels

extension ModelRunner {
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
        var reloadAfterRestart = true
        // Other devices get HTTPS too; a listener that cannot start leaves the server running and says why in status.
        var https: ModelHTTPSRelay?
        let root = store.directory.deletingLastPathComponent(), wasShared = ModelNetworkSetting.enabled(root: root)
        if wasShared {
            let started = ModelHTTPS.start(serverPort: session.port, root: store.directory.deletingLastPathComponent()) { watch.runtimeReady }
            https = started.relay
            updateSession(session.id) {
                $0.httpsPort = started.port; $0.httpsNote = started.note; $0.httpsHost = started.host; $0.httpsAddress = started.address
            }
        }
        // Published while the relay listens and removed before it stops. In the background, so a slow Tailscale delays no start.
        let tailscale = ModelTailscale(root: store.directory.deletingLastPathComponent()), publishing = NSLock()
        nonisolated(unsafe) var relayEnded = false
        if let port = https.map({ _ in ModelHTTPS.port(forServer: session.port) }), tailscale.wanted {
            nonisolated(unsafe) let tailscale = tailscale
            Thread.detachNewThread {
                publishing.withLock {
                    guard !relayEnded else { return }
                    do { try tailscale.publish(httpsPort: port) } catch { err("not shared through Tailscale: \(error)") }
                }
            }
        }
        defer {
            publishing.withLock {
                relayEnded = true
                do { try tailscale.unpublish() } catch { err("\(error)") }
            }
            if let https { https.stop(); NoodleOwnedPorts.shared.release(ModelHTTPS.port(forServer: session.port)) }
        }
        while !runnerStopping {
            // The arguments still open the port to the network. A company's profile may have closed it since.
            guard !wasShared || ModelNetworkSetting.enabled(root: root) else {
                fail(session.id, "sharing with other devices was turned off, so the model did not restart. Start it again.")
                return
            }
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
            let shouldReload = generation > 1 && reloadAfterRestart
            reloadAfterRestart = true
            nonisolated(unsafe) let runner = self
            Thread.detachNewThread { runner.afterStart(session.id, generation: generation, reload: shouldReload, watch: watch) }
            let child = childPID
            Thread.detachNewThread { runner.watchMemory(session, child: child, generation: generation, watch: watch) }
            var waitStatus: Int32 = 0
            while waitpid(childPID, &waitStatus, 0) < 0, errno == EINTR {}
            runnerChild = 0
            watch.runtimeExited()
            guard !runnerStopping, readSession()?.id == session.id else { return }
            if watch.takeMemoryRestart() {
                reloadAfterRestart = false
                continue
            }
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
        // The server inherits this, so the prompts it saves on disk are readable by this user only.
        umask(0o077)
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
            let arguments: [String]
            if session.llamaServer == true {
                let llama = try ModelMLXRuntime.llamaArguments(session, store: store)
                arguments = llama.arguments
                session.contextTokens = ModelMLXRuntime.value(of: "-c", in: arguments)
                session.cpuMoELayers = ModelMLXRuntime.value(of: "--n-cpu-moe", in: arguments)
                session.expertLayers = llama.expertLayers
                session.mappedWeightBytes = llama.weightBytes
                session.allOnGPUBytes = llama.allOnGPUBytes
            } else {
                arguments = try ModelMLXRuntime.arguments(session, store: store, pinned: isPinned(session.model))
                session.contextTokens = ModelMLXRuntime.value(of: "--ctx-size", in: arguments)
            }
            try save(session)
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
final class RunnerWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var answered = false
    private var readyGeneration = 0
    private var memoryRestart = false
    private var memoryRestartedGeneration: Int?
    var generation: Int { lock.withLock { current } }
    var everReady: Bool { lock.withLock { answered } }
    func next() -> Int { lock.withLock { current += 1; return current } }
    func markReady(generation: Int) { lock.withLock { answered = true; readyGeneration = generation } }
    /// The runtime we started is running and has answered: the only time the HTTPS relay may reach the model port.
    var runtimeReady: Bool { lock.withLock { readyGeneration != 0 && readyGeneration == current } }
    func runtimeExited() { lock.withLock { readyGeneration = 0 } }
    func requestMemoryRestart(generation: Int) -> Bool {
        lock.withLock {
            guard memoryRestartedGeneration != generation else { return false }
            memoryRestartedGeneration = generation
            memoryRestart = true
            return true
        }
    }
    func takeMemoryRestart() -> Bool { lock.withLock { defer { memoryRestart = false }; return memoryRestart } }
}

extension ModelRunner {
    /// Marks the runtime ready and, after a restart, reloads the selected model. A newer generation retires this thread.
    fileprivate func afterStart(_ id: String, generation: Int, reload: Bool, watch: RunnerWatch) {
        let stale = { watch.generation != generation || runnerStopping }
        let answered = waitFor({ stale() || (readSession().map { ready($0) } ?? false) }, seconds: 180)
        guard !stale() else { return }
        guard answered else { return fail(id, "the restarted model runtime did not become ready") }
        watch.markReady(generation: generation)
        guard reload else { return }
        do {
            try store.withLock("launch") {
                guard !stale(), var session = liveSession(), session.id == id else { return }
                try preload(session.model, session: &session)
                try save(session)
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
        var pressed = false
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
            // Once per episode, off this thread so the watchdog keeps its timing.
            if level >= ModelMemoryWatchdog.warning, !pressed {
                pressed = true
                nonisolated(unsafe) let runner = self
                Thread.detachNewThread { runner.reclaimForPressure(session) }
            } else if level < ModelMemoryWatchdog.warning, pressed {
                pressed = false
                updateSession(session.id) { $0.budgetNote = nil }
            }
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
                if restartAfterUnloadIfNeeded(session, child: child, name: name, generation: generation, watch: watch) { return }
                unloadedLog = logModified()
                recordCrash(session.id, restarting: false, unloadedLog: unloadedLog?.timeIntervalSince1970)
                continue
            }
            guard watchdog.shouldStop(level: level, swapUsed: swap, now: Date()) else { continue }
            stopForMemory(session, child: child, note: ModelMemoryWatchdog.message(model: name))
            return
        }
    }

    /// mlx-serve's own request gauges, because a long reply can go a minute without a log line. Unreachable, disabled or
    /// unreadable counts as busy. llama-server logs every few seconds while it works, so its log's age is enough.
    func isIdle(_ session: Session) -> Bool {
        if session.llamaServer == true { return true }
        guard let base = URL(string: "http://\(session.host):\(session.port)"),
              let data = try? request("metrics.json", session: session, at: base, timeout: 3) else { return false }
        return ModelMemoryGuard.isIdle(metrics: data)
    }

    func restartAfterUnloadIfNeeded(_ session: Session, child: pid_t, name: String, generation: Int, watch: RunnerWatch,
                                      terminate: ((pid_t) -> Void)? = nil) -> Bool {
        let afterUnload = session.process.flatMap { self.footprint($0.pid) }
        let beforeLoad = readSession()?.footprintBeforeLoad ?? session.footprintBeforeLoad
        let otherLoaded = (try? records(session).contains { $0.loaded == true }) ?? true
        guard ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: afterUnload,
            footprintBeforeLoad: beforeLoad,
            otherModelLoaded: otherLoaded
        ) else { return false }
        let stillOtherLoaded = (try? records(session).contains { $0.loaded == true }) ?? true
        guard !stillOtherLoaded, isIdle(session) else { return false }
        guard watch.requestMemoryRestart(generation: generation) else { return false }
        err("\(ModelMemoryGuard.restartedAfterUnloadMessage) (\(name))")
        updateSession(session.id) { $0.unloadRestartNote = ModelMemoryGuard.restartedAfterUnloadMessage }
        if let terminate {
            terminate(child)
        } else {
            kill(child, SIGTERM)
            let deadline = Date().addingTimeInterval(5)
            while runnerChild == child, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if runnerChild == child { kill(child, SIGKILL) }
        }
        return true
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
        updateSession(id) { session in
            if let unloadedLog { session.memoryUnloadedLog = unloadedLog; return }
            if restarting { session.restarts = (session.restarts ?? 0) + 1 }
            session.lastCrash = detail
        }
    }

    func updateSession(_ id: String, _ change: (inout Session) -> Void) {
        guard !runnerStopping else { return }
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
        change(&session)
        try? save(session)
    }

    func logModified() -> Date? { (try? files.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date }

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
