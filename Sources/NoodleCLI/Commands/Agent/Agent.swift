import Darwin
import Foundation
import os
import NoodleAgent
import NoodleCore

// noodle agent: run Claude Code or Codex on a copy of a folder in a disposable container (ADR 0010).

let agentUsage = """
usage: noodle agent build [--codex]
       noodle agent run <folder> --task <text> | --task-file <file> [options]
       noodle agent run <folder> --interactive [--task <first message>] [options]
       noodle agent allow [<site>] [--project <folder>] [--remove]
       noodle agent list [--json] | show <id> | diff <id> | apply <id> [--allow-risky] | undo <id> | rm <id>

run options:
  --interactive          talk to Claude Code in this terminal, then review the patch as usual (API key or --local, no Claude plan login)
  --budget <usd>         hard spend cap for the run (default 1.00, max 20 without --allow-large-budget)
  --timeout <dur>        wall-clock cap, e.g. 90s, 20m, 1h (default 20m, 1h with --local, 4h with --interactive)
  --model <id>           Claude Code: \(AgentSandbox.claudeModels.joined(separator: ", ")) (default \(AgentSandbox.defaultModel))
                         Codex: \(AgentSandbox.codexModels.joined(separator: ", "))
  --local <model>        use a model installed on this Mac instead: free, no key, nothing goes to Anthropic
  --effort <level>       low, medium, high, xhigh, max (default medium)
  --cpus <n>             agent CPUs (default 2, max \(Int(AgentSandbox.maxCPUs)))
  --memory <size>        agent memory, e.g. 2g (default 2g, max \(AgentSandbox.maxMemoryMiB / 1024)g)
  --allow-host <name>    add an exact HTTPS host to the egress allow list (repeatable)
  --no-registries        no package registries (default: read-only npm mirror, PyPI, crates.io index and downloads)
  --no-project-settings  do not load the project's .claude settings, CLAUDE.md or AGENTS.md
  --keep                 keep the copied workspace after the run
  --allow-large-budget   allow a budget above 20 USD
  --json                 print events as NDJSON

Claude Code runs in the sandbox, or Codex when the model is one of OpenAI's. Codex takes its key from \(AgentProgram.codex.keyVariable)
only. For Claude Code the API key comes from NOODLE_AGENT_KEY_COMMAND, else \(AgentKeySource.environmentKeyName),
else `fnox get \(AgentKeySource.defaultKeyName)`. It is never stored and reaches only the sandbox's gateway, over stdin.
Your folder is copied; nothing changes it until `noodle agent apply`, which stages the change and never commits.
"""

var agentStore: AgentRunStore { AgentRunStore(noodleRoot: paths.root) }

func agentDocker() -> DockerCLI {
    guard let docker = which("docker") else { die("docker CLI not found on PATH. Run `noodle tools install`.", code: 127) }
    return DockerCLI(executable: docker, socketPath: socketPath, base: env.merging(dockerEnv) { $1 })
}

func cmdAgent(_ args: [String]) {
    switch args.first {
    case "build": agentBuild(Array(args.dropFirst()))
    case "run": agentRun(Array(args.dropFirst()))
    case "allow": agentAllow(Array(args.dropFirst()))
    case "list": agentList(Array(args.dropFirst()))
    case "show" where args.count == 2: agentShow(args[1])
    case "diff" where args.count == 2: agentDiff(args[1])
    case "apply" where args.count == 2: agentApply(args[1], allowRisky: false)
    case "apply" where args.count == 3 && args[2] == "--allow-risky": agentApply(args[1], allowRisky: true)
    case "undo" where args.count == 2:
        do {
            let staged = try agentStore.undo(args[1])
            out("undid \(args[1]): its changes are out of your folder again")
            if !staged.isEmpty { out("you staged these since, so git still has the run's changes in them: \(AgentEvent.printable(staged.joined(separator: ", ")))") }
        } catch { die(error.localizedDescription) }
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
    let stopped = OSAllocatedUnfairLock(initialState: false)
    let docker = agentDocker()
    let ctx = agentContext()
    let agent: AgentProgram = args.contains("--codex") ? .codex : .claude
    let more = args.filter { $0 != "--codex" }
    out("building \(agent.image) from \(ctx)")
    fflush(stdout)
    // The app reads this through a pipe: closing it must not end a build halfway, and Stop must also stop docker.
    signal(SIGPIPE, SIG_IGN)
    do {
        let p = try docker.spawn(["build", "-t", agent.image, "--target", agent.buildTarget] + more + [ctx]) { line in print(line); fflush(stdout) }
        let signals = StopSignals { _ in stopped.withLock { $0 = true }; p.terminate() }
        let code = p.wait()
        signals.cancel()
        if stopped.withLock({ $0 }) { die("setup was stopped", code: 130) }
        if code != 0 { die("image build failed (\(code))", code: code) }
    } catch { die(error.localizedDescription) }
}

var agentSites: AgentAllowedSites { AgentAllowedSites(noodleRoot: paths.root) }

/// `noodle agent allow [<site>] [--project <folder>] [--remove]`: without a site it prints the project's list.
private func agentAllow(_ args: [String]) {
    var site: String?, folder = FileManager.default.currentDirectoryPath, remove = false
    var rest = args[...]
    while let word = rest.popFirst() {
        switch word {
        case "--remove": remove = true
        case "--project":
            guard let value = rest.popFirst() else { die("--project needs a folder", code: 2) }
            folder = value.hasPrefix("/") ? value : folder + "/" + value
        default:
            guard !word.hasPrefix("-"), site == nil else { die(agentUsage, code: 2) }
            site = word
        }
    }
    guard site != nil || !remove else { die(agentUsage, code: 2) }
    let project = URL(fileURLWithPath: folder)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else { die("folder does not exist: \(folder)") }
    do {
        guard let site else {
            let hosts = try agentSites.hosts(for: project)
            return out(hosts.isEmpty ? "no extra sites allowed for this project" : hosts.joined(separator: "\n"))
        }
        if remove {
            guard try agentSites.remove(site, for: project) else { die("\(site) was not allowed for this project") }
            out("\(site) is no longer allowed for agent runs on \(project.path)")
        } else {
            try agentSites.allow(site, for: project)
            out("agent runs on \(project.path) can now reach \(site) over HTTPS, including to send data")
        }
    } catch { die(error.localizedDescription) }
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
        let cost = r.local == true ? "free".padding(toLength: 13, withPad: " ", startingAt: 0) : String(format: "$%.4f/$%.2f", r.gatewaySpentUSD, r.budgetUSD)
        out(String(format: "%@  %@  %@  %3d files  %@", r.id, status, cost, r.filesChanged.count, r.folder))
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
        let meta = try agentStore.load(id)
        let data = (try? Data(contentsOf: agentStore.patchFile(id))) ?? Data()
        guard !data.isEmpty else { out("run \(id) produced no changes"); return }
        let risky = AgentPatchReview.findings(in: String(decoding: data, as: UTF8.self))
        if !risky.isEmpty && !allowRisky {
            for f in risky { err("  \(AgentPatchReview.display(Data(f.path.utf8))): \(f.reason)") }
            die("run \(id) touches files that need a closer look (above). Review `noodle agent diff \(id)`, then rerun with --allow-risky.")
        }
        let result = try agentStore.apply(data, of: id)
        if !result.isEmpty { out(result) }
        out("applied \(meta.filesChanged.count) files to \(meta.folder). Nothing was committed; in a git repository the change is staged.\nundo: noodle agent undo \(id)")
    } catch { die(error.localizedDescription) }
}
