import Darwin
import Foundation
import NoodleAgent
import NoodleCore

// noodle agent run: the options, the run itself and what it prints at the end.

private struct AgentRunOptions {
    var folder: String?
    var task: String?
    var budget = 1.0
    var timeout: Int?
    var model = AgentSandbox.defaultModel
    var local = false
    var hosted: String?   // a flag that means nothing for a local model
    var effort = "medium"
    var cpus = 2.0
    var memory = 2048
    var hosts = [String]()
    var registries = true
    var project = true
    var keep = false
    var large = false
    var json = false
    var interactive = false

    init(_ args: [String]) {
        var i = 0
        var localModel: String?
        func value(_ flag: String) -> String {
            i += 1
            guard i < args.count else { die("\(flag) needs a value", code: 2) }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--task": task = value(a)
            case "--task-file":
                let f = value(a)
                guard let t = try? String(contentsOfFile: f, encoding: .utf8) else { die("cannot read \(f)") }
                task = t
            case "--budget": guard let n = Double(value(a)) else { die("--budget takes dollars, e.g. 1.50", code: 2) }; budget = n; hosted = a
            case "--timeout": guard let n = parseDuration(value(a)) else { die("--timeout takes e.g. 90s, 20m or 1h", code: 2) }; timeout = n
            case "--model": model = value(a); hosted = a
            case "--local": localModel = value(a)
            case "--effort": effort = value(a); hosted = a
            case "--cpus": guard let n = Double(value(a)) else { die("--cpus takes a number", code: 2) }; cpus = n
            case "--memory": guard let n = parseMemoryMiB(value(a)) else { die("--memory takes e.g. 2g or 1536m", code: 2) }; memory = n
            case "--allow-host": hosts.append(value(a))
            default:
                if !setSwitch(a) {
                    if a.hasPrefix("-") || folder != nil { die(agentUsage, code: 2) }
                    folder = a
                }
            }
            i += 1
        }
        guard let localModel else { return }
        if let hosted { die("\(hosted) cannot be used with --local", code: 2) }
        (model, local) = (localModel, true)
    }

    /// Flags that take no value. False when `flag` is not one of them.
    private mutating func setSwitch(_ flag: String) -> Bool {
        switch flag {
        case "--no-registries": registries = false
        case "--no-project-settings": project = false
        case "--keep": keep = true
        case "--allow-large-budget": large = true
        case "--json": json = true
        case "--interactive": interactive = true
        default: return false
        }
        return true
    }
}

func agentRun(_ args: [String]) {
    let opts = AgentRunOptions(args)
    guard let folder = opts.folder, let task = opts.task ?? (opts.interactive ? "" : nil) else { die(agentUsage, code: 2) }
    if opts.interactive, let refusal = AgentRunConfig.interactiveRefusal(json: opts.json, stdinIsTerminal: isatty(STDIN_FILENO) == 1,
                                                                        stdoutIsTerminal: isatty(STDOUT_FILENO) == 1,
                                                                        inForeground: tcgetpgrp(STDIN_FILENO) == getpgrp()) {
        die(refusal, code: 2)
    }
    let absolute = folder.hasPrefix("/") ? folder : FileManager.default.currentDirectoryPath + "/" + folder
    var config = AgentRunConfig(folder: absolute, task: task)
    config.budgetUSD = opts.budget; config.interactive = opts.interactive
    config.timeoutSeconds = opts.timeout ?? AgentRunConfig.defaultTimeout(local: opts.local, interactive: opts.interactive)
    config.model = opts.model; config.local = opts.local; config.effort = opts.effort
    config.cpus = opts.cpus; config.memoryMiB = opts.memory; config.extraHosts = opts.hosts
    config.registries = opts.registries; config.projectSettings = opts.project; config.keep = opts.keep; config.allowLargeBudget = opts.large
    // Test hooks for the e2e suite: another sandbox image and a fake model API.
    if let image = env["NOODLE_AGENT_IMAGE"], !image.isEmpty { config.image = image }
    if let upstream = env["NOODLE_AGENT_UPSTREAM"], !upstream.isEmpty { config.upstream = upstream }
    do {
        let folder = try config.validate()
        config.extraHosts += try agentSites.hosts(for: folder).filter { !config.extraHosts.contains($0) && !config.agent.isOwnSite($0) }   // allowed for the other agent
        try config.validate()
    } catch { die(error.localizedDescription, code: 2) }
    let keySource = opts.local ? nil : AgentKeySource.resolve(for: config.agent, environment: env, home: home)
    guard opts.local || keySource != nil else {
        if config.agent == .codex { die("no API key: \(config.model) needs one from OpenAI in \(config.agent.keyVariable)") }
        die("no API key: set \(AgentKeySource.environmentKeyName), or NOODLE_AGENT_KEY_COMMAND, or store \(AgentKeySource.defaultKeyName) in fnox")
    }

    let orchestrator = AgentOrchestrator(config: config, docker: agentDocker(), store: agentStore, keySource: keySource,
                                         noodle: selfDirectory() + "/noodle")
    // A closed pipe or terminal must not kill the CLI before teardown: SIGPIPE is ignored and
    // SIGINT, SIGTERM and SIGHUP all ask the orchestrator to stop, which then tears down.
    signal(SIGPIPE, SIG_IGN)
    let signals = StopSignals { _ in orchestrator.cancel() }
    defer { signals.cancel() }

    let json = opts.json
    do {
        let meta = try orchestrator.run { event in
            if json {
                if case .raw = event { return }
                print(event.jsonLine); fflush(stdout)
            } else if let line = event.display {
                print(AgentEvent.printable(line)); fflush(stdout)
            }
        }
        if let s = meta.summary, !s.isEmpty { out("\n" + AgentEvent.printable(s)) }
        if let note = meta.note { out("\n" + AgentEvent.printable(note)) }
        printBlockedSites(meta, interactive: opts.interactive)
        out("\nreview: noodle agent diff \(meta.id)\napply:  noodle agent apply \(meta.id)")
        if meta.status != .succeeded { exit(1) }
    } catch {
        die(error.localizedDescription)
    }
}

/// The end of a run names what it was refused, with the command that allows it. Nothing is allowed by itself.
private func printBlockedSites(_ meta: AgentRunMeta, interactive: Bool) {
    // An interactive session refuses sign-in sites, and Codex OpenAI's own, so they are not offered either.
    let blocked = meta.blockedEgress.filter {
        let name = String($0.prefix { $0 != ":" })
        return !(interactive && AgentRunConfig.isSignInSite(name)) && !AgentProgram(model: meta.model).isOwnSite(name)
    }
    let (sites, others, refused) = AgentAllowedSites.offers(blocked, allowed: meta.allowHosts)
    if !refused.isEmpty {
        out("\nAllowed, but the connection failed (no IPv4 address, or it answered as another name): \(refused.joined(separator: ", "))")
    }
    guard !sites.isEmpty || !others.isEmpty else { return }
    let count = sites.count + others.count
    out("\n\(count) \(count == 1 ? "site was" : "sites were") blocked. To allow one for this project from now on:")
    let folder = "'" + meta.folder.replacingOccurrences(of: "'", with: "'\\''") + "'"
    for site in sites { out("  noodle agent allow \(site) --project \(AgentEvent.printable(folder))") }
    for other in others { out("  \(AgentEvent.printable(other)) (cannot be allowed: only names on port 443)") }
}
