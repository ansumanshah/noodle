import Foundation
import NoodleCore

/// Runs one agent task end to end: copy, sandbox, stream, collect the patch, tear down.
/// Teardown runs on every exit path, including budget kills, timeouts and setup failures.
public final class AgentOrchestrator: @unchecked Sendable {
    public let config: AgentRunConfig
    public let docker: DockerCLI
    public let store: AgentRunStore
    /// Nil only for a run on a local model.
    public let keySource: AgentKeySource?
    public let git: String
    /// The command that loads a local model.
    let noodle: String
    /// How long to wait for the proxy's ready line.
    public var proxyReadyTimeout: TimeInterval = 30
    /// Resolves a host to the IPv4 addresses the proxy may dial. Tests replace it.
    public var resolveHost: @Sendable (String) -> [String] = AgentPins.resolve

    let lock = NSLock()
    var meta: AgentRunMeta?
    var proxyReady = false
    var stopReason: AgentRunStatus?
    var eventsHandle: FileHandle?
    var lastMessage: String?
    /// The proxy's own reason when it stops before it is ready.
    var proxyError: String?

    public init(config: AgentRunConfig, docker: DockerCLI, store: AgentRunStore, keySource: AgentKeySource?, git: String = "/usr/bin/git", noodle: String = "") {
        self.config = config
        self.docker = docker
        self.store = store
        self.keySource = keySource
        self.git = git
        self.noodle = noodle
    }

    /// Asks a running orchestrator to stop (Ctrl-C). Safe from any thread.
    public func cancel() {
        lock.withLock {
            // Claude Code ends on a second Ctrl-C. One more, once it is gone, does not make a finished session a cancelled one.
            if config.interactive, meta?.agentExitCode == 0 { return }
            if stopReason == nil { stopReason = .cancelled }
        }
    }

    /// Waits for the agent, stopping it on a timeout or a cancel, and records its exit code.
    private func watch(_ agentProcess: any AgentProcess, plan: AgentSandboxPlan, started: Date, _ emit: @Sendable (AgentEvent) -> Void) {
        while agentProcess.isRunning {
            if lock.withLock({ stopReason }) == nil, Date().timeIntervalSince(started) > TimeInterval(config.timeoutSeconds) {
                lock.withLock { stopReason = .timedOut }
            }
            if let reason = lock.withLock({ stopReason }) {
                // An open session owns the screen, so it hears why only after it closed.
                if !config.interactive { emit(.status("stopping agent: \(reason.rawValue)")) }
                docker.run(plan.killAgent)
                agentProcess.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        if config.interactive { closeSession(agentProcess, plan: plan) }
        let code = agentProcess.wait()
        let reason = lock.withLock { () -> AgentRunStatus? in meta?.agentExitCode = code; return stopReason }
        guard config.interactive, let reason else { return }
        switch reason {
        case .budgetExceeded: emit(.status("the session was closed: its budget is used up"))
        case .timedOut: emit(.status("the session was closed: its time limit was reached"))
        default: emit(.status("the session was stopped"))
        }
    }

    public func run(onEvent: @escaping @Sendable (AgentEvent) -> Void) throws -> AgentRunMeta {
        guard config.local || !CompanySettings.current.isCloudAIOff else { throw CompanyRefusal.cloudAI }
        let source = try config.validate()
        let runLock = try store.lock()
        defer { runLock.release() }

        guard docker.run(["image", "inspect", "--format", "{{.Id}}", config.image]).code == 0 else {
            throw AgentError.docker("image \(config.image) is missing; run `noodle agent build\(config.agent == .codex ? " --codex" : "")` first")
        }
        // First, or an agent left by a killed run keeps the local model busy.
        reapLeftovers()
        let (key, pins, reachable) = try modelAccess(onEvent)

        let id = AgentRunStore.newID()
        try store.create(id)
        let workspace = AgentWorkspace(source: source, work: store.workDir(id), scratch: store.scratchDir(id), git: git)
        let plan = AgentSandboxPlan(runID: id, config: reachable, workDir: workspace.work, inputDir: store.inputDir(id), pins: pins)
        var m = AgentRunMeta(id: id, folder: source.path, task: config.recordedTask, model: config.model, budgetUSD: config.budgetUSD,
                             timeoutSeconds: config.timeoutSeconds, cpus: config.cpus, memoryMiB: config.memoryMiB,
                             allowHosts: config.allowHosts, image: config.image, status: .running, startedAt: Date())
        m.local = config.local ? true : nil
        try store.save(m)
        lock.withLock { meta = m }
        FileManager.default.createFile(atPath: store.eventsFile(id).path, contents: nil)
        eventsHandle = try? FileHandle(forWritingTo: store.eventsFile(id))
        defer { try? eventsHandle?.close() }

        let emit: @Sendable (AgentEvent) -> Void = onEvent
        emit(.status("run \(id): copying \(source.path)"))
        if config.local { emit(.status("the model runs on this Mac; nothing goes to Anthropic")) } else if config.upstream != config.agent.upstream { emit(.status("model calls go to \(config.upstream), not \(config.agent.upstream)")) }
        var proxy: StreamingProcess?
        var agent: (any AgentProcess)?
        var base: String?
        var failure: Error?

        do {
            base = try workspace.prepare()
            try plan.promptFile.write(to: plan.inputDir.appendingPathComponent("prompt.txt"))
            try checkCancelled()
            try check(docker.run(plan.createNetwork), "create the internal network")
            try check(docker.run(plan.createProxy), "create the proxy container")
            try check(docker.run(plan.connectProxy), "attach the proxy to the bridge")
            try checkCancelled()
            let proxyProcess = try docker.spawn(plan.startProxy, withInput: true) { [weak self] line in self?.handle(line, from: .proxy, emit) }
            proxy = proxyProcess
            try proxyProcess.send(key.stdinLine)
            try waitForProxy(proxyProcess)
            try checkCancelled()
            let proxyIP = try proxyAddress(plan)

            emit(.status("starting agent: \(config.model), \(config.local ? "free" : "budget $\(config.budgetUSD)"), stops after \(config.timeoutSeconds >= 60 ? "\(config.timeoutSeconds / 60) min" : "\(config.timeoutSeconds) s")"))
            if config.interactive { emit(.status("leave with /exit; your folder stays as it is until you apply")) }
            let command = plan.runAgent(proxyIP: proxyIP)
            let agentProcess: any AgentProcess = try config.interactive
                ? docker.attach(command)
                : docker.spawn(command) { [weak self] line in self?.handle(line, from: .agent, emit) }
            agent = agentProcess
            watch(agentProcess, plan: plan, started: Date(), emit)
        } catch {
            failure = error
        }

        // Collect whatever the agent left before tearing anything down.
        if let base, FileManager.default.fileExists(atPath: workspace.work.path) {
            do {
                let after = try workspace.snapshot("after")
                let (patch, files) = try workspace.diff(from: base, to: after)
                try patch.write(to: store.patchFile(id))
                lock.withLock { meta?.patchBytes = patch.count; meta?.filesChanged = files }
            } catch {
                failure = failure ?? error
            }
        }

        for args in plan.teardown { docker.run(args) }
        proxy?.terminate()
        agent?.terminate()
        proxy?.wait()
        agent?.wait()
        if config.keep { try? FileManager.default.removeItem(at: workspace.scratch) } else { workspace.remove() }

        m = lock.withLock { meta } ?? m
        m.endedAt = Date()
        if let reason = lock.withLock({ stopReason }) {
            m.status = reason
        } else if failure != nil {
            m.status = .failed
        } else {
            m.status = (m.agentExitCode == 0) ? .succeeded : .failed
        }
        if let failure, m.note == nil { m.note = failure.localizedDescription }
        try store.save(m)
        emit(.status("run \(id) \(m.status.rawValue): \(m.filesChanged.count) files changed\(config.local ? "" : ", gateway spend $" + String(format: "%.4f", m.gatewaySpentUSD))"))
        if let failure, m.status == .failed { throw failure }
        return m
    }

    private func check(_ r: (code: Int32, out: String), _ what: String) throws {
        guard r.code == 0 else { throw AgentError.docker("cannot \(what): \(r.out)") }
    }

    private func checkCancelled() throws {
        if let reason = lock.withLock({ stopReason }) { throw AgentError.docker("stopped during setup: \(reason.rawValue)") }
    }

    /// One run at a time holds the lock, so anything still labelled as an agent run belongs to a
    /// run that died without teardown (a killed CLI, a closed terminal). Remove it before starting.
    private func reapLeftovers() {
        let filter = "label=\(AgentSandboxPlan.label)"
        let containers = docker.run(["ps", "-aq", "--filter", filter]).out.split(separator: "\n").map(String.init)
        if !containers.isEmpty { docker.run(["rm", "-f"] + containers) }
        for net in docker.run(["network", "ls", "-q", "--filter", filter]).out.split(separator: "\n") where !net.isEmpty {
            docker.run(["network", "rm", String(net)])
        }
    }

    private func waitForProxy(_ proxy: StreamingProcess) throws {
        let deadline = Date().addingTimeInterval(proxyReadyTimeout)
        while Date() < deadline {
            if lock.withLock({ proxyReady }) { return }
            try checkCancelled()
            if !proxy.isRunning {
                proxy.wait()  // for its last line
                let reason = lock.withLock { proxyError }.map { ": \($0)" } ?? ""
                throw AgentError.docker("the proxy container exited before it was ready\(reason)")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw AgentError.docker("the proxy container was not ready after \(Int(proxyReadyTimeout))s")
    }
}
