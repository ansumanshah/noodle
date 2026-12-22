import Darwin
import Foundation
import NoodleAgent
import NoodleCore

// noodle agent: run headless Claude Code on a copy of a folder in a disposable container (ADR 0010).

private let agentUsage = """
usage: noodle agent build
       noodle agent run <folder> --task <text> | --task-file <file> [options]
       noodle agent list [--json] | show <id> | diff <id> | apply <id> [--allow-risky] | rm <id>

run options:
  --budget <usd>         hard spend cap for the run (default 1.00, max 20 without --allow-large-budget)
  --timeout <dur>        wall-clock cap, e.g. 90s, 20m, 1h (default 20m)
  --model <id>           \(AgentSandbox.pricedModels.joined(separator: ", ")) (default \(AgentSandbox.defaultModel))
  --effort <level>       low, medium, high, xhigh, max (default medium)
  --cpus <n>             agent CPUs (default 2, max \(Int(AgentSandbox.maxCPUs)))
  --memory <size>        agent memory, e.g. 2g (default 2g, max \(AgentSandbox.maxMemoryMiB / 1024)g)
  --allow-host <name>    add an exact HTTPS host to the egress allow list (repeatable)
  --no-registries        no package registries (default: read-only npm mirror, PyPI, crates.io index and downloads)
  --no-project-settings  do not load the project's .claude settings or CLAUDE.md
  --keep                 keep the copied workspace after the run
  --allow-large-budget   allow a budget above 20 USD
  --json                 print events as NDJSON

Headless Claude Code runs in the sandbox. The API key comes from NOODLE_AGENT_KEY_COMMAND, else \(AgentKeySource.environmentKeyName),
else `fnox get \(AgentKeySource.defaultKeyName)`. It is never stored and reaches only the sandbox's gateway, over stdin.
Your folder is copied; nothing changes it until `noodle agent apply`, which stages the change and never commits.
"""

private var agentStore: AgentRunStore { AgentRunStore(noodleRoot: paths.root) }

private func agentDocker() -> DockerCLI {
    guard let docker = which("docker") else { die("docker CLI not found on PATH. Run `noodle tools install`.", code: 127) }
    return DockerCLI(executable: docker, socketPath: socketPath, base: env.merging(dockerEnv) { $1 })
}

func cmdAgent(_ args: [String]) {
    switch args.first {
    case "build": agentBuild(Array(args.dropFirst()))
    case "run": agentRun(Array(args.dropFirst()))
    case "list": agentList(Array(args.dropFirst()))
    case "show" where args.count == 2: agentShow(args[1])
    case "diff" where args.count == 2: agentDiff(args[1])
    case "apply" where args.count == 2: agentApply(args[1], allowRisky: false)
    case "apply" where args.count == 3 && args[2] == "--allow-risky": agentApply(args[1], allowRisky: true)
    case "rm" where args.count == 2:
        do { try agentStore.remove(args[1]); out("removed \(args[1])") } catch { die(error.localizedDescription) }
    case nil, "help", "-h", "--help": out(agentUsage)
    default: die(agentUsage, code: 2)
    }
}

/// tools/agent-sandbox from NOODLE_AGENT_CONTEXT, the app's Resources, or the source checkout.
private func agentContext() -> String {
    let fm = FileManager.default
    var candidates: [String] = []
    if let e = env["NOODLE_AGENT_CONTEXT"], !e.isEmpty { candidates.append(e) }
    if let r = paths.resourcesDirectory { candidates.append(r.appendingPathComponent("agent-sandbox").path) }
    var dir = URL(fileURLWithPath: selfDirectory())
    for _ in 0..<6 {
        candidates.append(dir.appendingPathComponent("tools/agent-sandbox").path)
        dir.deleteLastPathComponent()
    }
    guard let found = candidates.first(where: { fm.fileExists(atPath: $0 + "/Dockerfile") }) else {
        die("cannot find the coding sandbox build files; reinstall Noodle")
    }
    return found
}

private func agentBuild(_ args: [String]) {
    let docker = agentDocker()
    let ctx = agentContext()
    out("building \(AgentSandbox.defaultImage) from \(ctx)")
    do {
        let p = try docker.spawn(["build", "-t", AgentSandbox.defaultImage] + args + [ctx]) { line in print(line) }
        let code = p.wait()
        if code != 0 { die("image build failed (\(code))", code: code) }
    } catch { die(error.localizedDescription) }
}

private struct AgentRunOptions {
    var folder: String?
    var task: String?
    var budget = 1.0
    var timeout = 20 * 60
    var model = AgentSandbox.defaultModel
    var effort = "medium"
    var cpus = 2.0
    var memory = 2048
    var hosts = [String]()
    var registries = true
    var project = true
    var keep = false
    var large = false
    var json = false

    init(_ args: [String]) {
        var i = 0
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
            case "--budget": guard let n = Double(value(a)) else { die("--budget takes dollars, e.g. 1.50", code: 2) }; budget = n
            case "--timeout": guard let n = parseDuration(value(a)) else { die("--timeout takes e.g. 90s, 20m or 1h", code: 2) }; timeout = n
            case "--model": model = value(a)
            case "--effort": effort = value(a)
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
    }

    /// Flags that take no value. False when `flag` is not one of them.
    private mutating func setSwitch(_ flag: String) -> Bool {
        switch flag {
        case "--no-registries": registries = false
        case "--no-project-settings": project = false
        case "--keep": keep = true
        case "--allow-large-budget": large = true
        case "--json": json = true
        default: return false
        }
        return true
    }
}

private func agentRun(_ args: [String]) {
    let opts = AgentRunOptions(args)
    guard let folder = opts.folder, let task = opts.task else { die(agentUsage, code: 2) }
    let absolute = folder.hasPrefix("/") ? folder : FileManager.default.currentDirectoryPath + "/" + folder
    var config = AgentRunConfig(folder: absolute, task: task)
    config.budgetUSD = opts.budget; config.timeoutSeconds = opts.timeout; config.model = opts.model; config.effort = opts.effort
    config.cpus = opts.cpus; config.memoryMiB = opts.memory; config.extraHosts = opts.hosts
    config.registries = opts.registries; config.projectSettings = opts.project; config.keep = opts.keep; config.allowLargeBudget = opts.large
    // Test hooks for the e2e suite: another sandbox image and a fake model API.
    if let image = env["NOODLE_AGENT_IMAGE"], !image.isEmpty { config.image = image }
    if let upstream = env["NOODLE_AGENT_UPSTREAM"], !upstream.isEmpty { config.upstream = upstream }
    do { try config.validate() } catch { die(error.localizedDescription, code: 2) }
    guard let keySource = AgentKeySource.resolve(environment: env, home: home) else {
        die("no API key: set \(AgentKeySource.environmentKeyName), or NOODLE_AGENT_KEY_COMMAND, or store \(AgentKeySource.defaultKeyName) in fnox")
    }

    let orchestrator = AgentOrchestrator(config: config, docker: agentDocker(), store: agentStore, keySource: keySource)
    // A closed pipe or terminal must not kill the CLI before teardown: SIGPIPE is ignored and
    // SIGINT, SIGTERM and SIGHUP all ask the orchestrator to stop, which then tears down.
    signal(SIGPIPE, SIG_IGN)
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM, SIGHUP] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler { orchestrator.cancel() }
        source.resume()
        sources.append(source)
    }
    defer { sources.forEach { $0.cancel() } }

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
        out("\nreview: noodle agent diff \(meta.id)\napply:  noodle agent apply \(meta.id)")
        if meta.status != .succeeded { exit(1) }
    } catch {
        die(error.localizedDescription)
    }
}

private func agentList(_ args: [String]) {
    let runs = agentStore.list()
    if args.first == "--json" {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        out(String(decoding: (try? enc.encode(runs)) ?? Data("[]".utf8), as: UTF8.self))
        return
    }
    if runs.isEmpty { out("no agent runs"); return }
    for r in runs {
        let status = r.status.rawValue.padding(toLength: 15, withPad: " ", startingAt: 0)
        out(String(format: "%@  %@  $%.4f/$%.2f  %3d files  %@", r.id, status, r.gatewaySpentUSD, r.budgetUSD, r.filesChanged.count, r.folder))
    }
}

private func agentShow(_ id: String) {
    do {
        let data = try Data(contentsOf: agentStore.metaFile(agentStore.load(id).id))
        out(String(decoding: data, as: UTF8.self))
    } catch { die(error.localizedDescription) }
}

private func agentDiff(_ id: String) {
    do {
        _ = try agentStore.load(id)
        let data = (try? Data(contentsOf: agentStore.patchFile(id))) ?? Data()
        if data.isEmpty { out("run \(id) produced no changes"); return }
        // Into a file or a pipe it stays the exact patch, so `git apply` can read it.
        FileHandle.standardOutput.write(isatty(STDOUT_FILENO) == 1 ? Data(AgentPatchReview.display(data).utf8) : data)
    } catch { die(error.localizedDescription) }
}

private func agentApply(_ id: String, allowRisky: Bool) {
    do {
        var meta = try agentStore.load(id)
        let data = (try? Data(contentsOf: agentStore.patchFile(id))) ?? Data()
        guard !data.isEmpty else { out("run \(id) produced no changes"); return }
        let risky = AgentPatchReview.findings(in: String(decoding: data, as: UTF8.self))
        if !risky.isEmpty && !allowRisky {
            for f in risky { err("  \(AgentPatchReview.display(Data(f.path.utf8))): \(f.reason)") }
            die("run \(id) touches files that need a closer look (above). Review `noodle agent diff \(id)`, then rerun with --allow-risky.")
        }
        let result = try applyAgentPatch(data, to: URL(fileURLWithPath: meta.folder))
        if !result.isEmpty { out(result) }
        meta.status = .applied
        try agentStore.save(meta)
        out("applied \(meta.filesChanged.count) files to \(meta.folder). Nothing was committed; in a git repository the change is staged.")
    } catch { die(error.localizedDescription) }
}
