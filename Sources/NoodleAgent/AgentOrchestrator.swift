import Foundation
import NoodleCore

/// Runs one agent task end to end: copy, sandbox, stream, collect the patch, tear down.
/// Teardown runs on every exit path, including budget kills, timeouts and setup failures.
public final class AgentOrchestrator: @unchecked Sendable {
    public let config: AgentRunConfig
    public let docker: DockerCLI
    public let store: AgentRunStore
    public let keySource: AgentKeySource
    public let git: String
    /// How long to wait for the proxy's ready line.
    public var proxyReadyTimeout: TimeInterval = 30
    /// Resolves a host to the IPv4 addresses the proxy may dial. Tests replace it.
    public var resolveHost: @Sendable (String) -> [String] = AgentPins.resolve

    private let lock = NSLock()
    private var meta: AgentRunMeta?
    private var proxyReady = false
    private var stopReason: AgentRunStatus?
    private var eventsHandle: FileHandle?

    public init(config: AgentRunConfig, docker: DockerCLI, store: AgentRunStore, keySource: AgentKeySource, git: String = "/usr/bin/git") {
        self.config = config
        self.docker = docker
        self.store = store
        self.keySource = keySource
        self.git = git
    }

    /// Asks a running orchestrator to stop (Ctrl-C). Safe from any thread.
    public func cancel() { lock.withLock { if stopReason == nil { stopReason = .cancelled } } }

    /// Waits for the agent, stopping it on a timeout or a cancel, and records its exit code.
    private func watch(_ agentProcess: StreamingProcess, plan: AgentSandboxPlan, started: Date, _ emit: @Sendable (AgentEvent) -> Void) {
        while agentProcess.isRunning {
            if lock.withLock({ stopReason }) == nil, Date().timeIntervalSince(started) > TimeInterval(config.timeoutSeconds) {
                lock.withLock { stopReason = .timedOut }
            }
            if let reason = lock.withLock({ stopReason }) {
                emit(.status("stopping agent: \(reason.rawValue)"))
                docker.run(plan.killAgent)
                agentProcess.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let code = agentProcess.wait()
        lock.withLock { meta?.agentExitCode = code }
    }

    public func run(onEvent: @escaping @Sendable (AgentEvent) -> Void) throws -> AgentRunMeta {
        let source = try config.validate()
        let runLock = try store.lock()
        defer { runLock.release() }

        guard docker.run(["image", "inspect", "--format", "{{.Id}}", config.image]).code == 0 else {
            throw AgentError.docker("image \(config.image) is missing; run `noodle agent build` first")
        }
        let key = try keySource.fetch()
        let pins = try resolvePins()
        reapLeftovers()

        let id = AgentRunStore.newID()
        try store.create(id)
        let workspace = AgentWorkspace(source: source, work: store.workDir(id), scratch: store.scratchDir(id), git: git)
        let plan = AgentSandboxPlan(runID: id, config: config, workDir: workspace.work, inputDir: store.inputDir(id), pins: pins)
        var m = AgentRunMeta(id: id, folder: source.path, task: config.task, model: config.model, budgetUSD: config.budgetUSD,
                             timeoutSeconds: config.timeoutSeconds, cpus: config.cpus, memoryMiB: config.memoryMiB,
                             allowHosts: config.allowHosts, image: config.image, status: .running, startedAt: Date())
        try store.save(m)
        lock.withLock { meta = m }
        FileManager.default.createFile(atPath: store.eventsFile(id).path, contents: nil)
        eventsHandle = try? FileHandle(forWritingTo: store.eventsFile(id))
        defer { try? eventsHandle?.close() }

        let emit: @Sendable (AgentEvent) -> Void = onEvent
        emit(.status("run \(id): copying \(source.path)"))
        if config.upstream != AgentSandbox.modelUpstream { emit(.status("model calls go to \(config.upstream), not \(AgentSandbox.modelUpstream)")) }
        var proxy: StreamingProcess?
        var agent: StreamingProcess?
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

            emit(.status("starting agent: \(config.model), budget $\(config.budgetUSD), timeout \(config.timeoutSeconds)s"))
            let agentProcess = try docker.spawn(plan.runAgent(proxyIP: proxyIP)) { [weak self] line in self?.handle(line, from: .agent, emit) }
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
        emit(.status("run \(id) \(m.status.rawValue): \(m.filesChanged.count) files changed, gateway spend $\(String(format: "%.4f", m.gatewaySpentUSD))"))
        if let failure, m.status == .failed { throw failure }
        return m
    }

    /// Pins every host the proxy may dial. The model upstream must resolve; an allowed host that does not is left out
    /// (the proxy refuses it). The guest policy holds at most 32 addresses.
    private func resolvePins() throws -> [String: [String]] {
        var pins: [String: [String]] = [:]
        let upstream = URL(string: config.upstream)?.host
        for host in AgentPins.hosts(for: config) {
            let ips = resolveHost(host)
            if ips.isEmpty, host == upstream { throw AgentError.docker("cannot resolve \(host)") }
            if !ips.isEmpty { pins[host] = ips }
        }
        guard pins.values.reduce(0, { $0 + $1.count }) <= GuestEgressRule.maxRules else {
            throw AgentError.invalid("too many allowed hosts: the sandbox pins at most \(GuestEgressRule.maxRules) addresses")
        }
        return pins
    }

    /// The proxy's IPv4 address on the internal network: the agent's only egress rule targets it. Also proves the
    /// guest enforces `dev.getnoodle.egress`: an older engine would ignore the label and leave the proxy unfiltered.
    private func proxyAddress(_ plan: AgentSandboxPlan) throws -> String {
        let r = docker.run(plan.inspectProxyIP)
        let parts = r.out.split(separator: " ").map(String.init)
        guard r.code == 0, parts.count == 2, let rules = GuestEgressRule.parse(label: parts.joined(separator: ",")),
              rules.count == 2, rules.allSatisfy({ $0.port == 0 && $0.prefix == 32 }) else {
            throw AgentError.docker("cannot read the proxy's address: \(r.out)")
        }
        let probe = docker.run(plan.probeEgress(gateway: parts[1])).out
        guard probe == "EPERM" || probe == "timeout" else {
            throw AgentError.docker("this engine does not enforce the sandbox's egress policy (probe: \(probe)); update Noodle")
        }
        return parts[0]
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
            if !proxy.isRunning { throw AgentError.docker("the proxy container exited before it was ready") }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw AgentError.docker("the proxy container was not ready after \(Int(proxyReadyTimeout))s")
    }

    /// The CLI must authenticate with the (placeholder) API key the gateway swaps out. Any other
    /// source would mean an OAuth login or a subscription is being billed instead.
    public static let expectedKeySource = "ANTHROPIC_API_KEY"

    /// Each docker process is one stream. The agent can print anything, including lines that look
    /// like proxy events, so only the proxy's own stream may produce proxy events.
    private func handle(_ line: String, from source: AgentEventSource, _ emit: @Sendable (AgentEvent) -> Void) {
        let events = AgentEvent.parse(line, from: source)
        lock.withLock {
            if let h = eventsHandle { try? h.write(contentsOf: Data((line + "\n").utf8)) }
        }
        for event in events {
            record(event)
            emit(event)
        }
    }

    private func record(_ event: AgentEvent) {
        lock.withLock {
            switch event {
            case .proxyReady: proxyReady = true
            case .meter(_, _, let spent):
                let previous = meta?.gatewaySpentUSD ?? 0
                meta?.gatewaySpentUSD = max(previous, spent)
                if spent >= config.budgetUSD, stopReason == nil { stopReason = .budgetExceeded }
            case .budgetExhausted(let spent):
                let previous = meta?.gatewaySpentUSD ?? 0
                meta?.gatewaySpentUSD = max(previous, spent)
                if stopReason == nil { stopReason = .budgetExceeded }
            case .egressDenied(let t):
                if meta?.blockedEgress.contains(t) == false { meta?.blockedEgress.append(t) }
            case .agentStart(_, let source) where source != Self.expectedKeySource:
                meta?.note = "Claude Code reported apiKeySource \(source.isEmpty ? "none" : source), expected \(Self.expectedKeySource); stopped"
                if stopReason == nil { stopReason = .failed }
            case .result(let subtype, _, let cost, _, let summary):
                meta?.cliCostUSD = cost
                meta?.summary = summary
                if subtype == "error_max_budget_usd", stopReason == nil { stopReason = .budgetExceeded }
                if cost >= config.budgetUSD, stopReason == nil { stopReason = .budgetExceeded }
            default: break
            }
        }
    }
}
