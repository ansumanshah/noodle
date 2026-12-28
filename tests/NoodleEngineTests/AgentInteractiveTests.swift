import Darwin
import Foundation
import Testing
@testable import NoodleAgent

// `noodle agent run --interactive`: the same sandbox with a person's terminal attached. No API call, no VM.

private func interactive(_ folder: String, task: String = "") -> AgentRunConfig {
    var c = AgentRunConfig(folder: folder, task: task)
    c.budgetUSD = 0.5
    c.interactive = true
    return c
}

private func plan(_ config: AgentRunConfig) -> AgentSandboxPlan {
    AgentSandboxPlan(runID: "r", config: config, workDir: URL(fileURLWithPath: "/runs/r/work"), inputDir: URL(fileURLWithPath: "/runs/r/input"))
}

@Test func anInteractiveSessionRunsInTheSameSandboxAsATask() {
    let session = plan(interactive("/Users/me/project")), task = plan(AgentRunConfig(folder: "/Users/me/project", task: "t"))
    var agent = session.runAgent(proxyIP: "10.99.0.2")
    #expect(Array(agent.prefix(4)) == ["run", "-it", "--detach-keys", "ctrl-^,ctrl-^,ctrl-^"])

    // Take away what a session adds, and the rest is a task's command without the headless budget flag.
    agent.removeSubrange(1...3)
    for value in AgentSandboxPlan.interactiveEnvironment + ["NOODLE_SESSION_SECONDS=\(session.config.timeoutSeconds + 30)"] {
        guard let at = agent.firstIndex(of: value) else { Issue.record("\(value) is missing"); return }
        agent.removeSubrange((at - 1)...at)
    }
    var headless = task.runAgent(proxyIP: "10.99.0.2")
    guard let budget = headless.firstIndex(of: "--max-budget-usd") else { Issue.record("a task has no budget flag"); return }
    headless.removeSubrange(budget...(budget + 1))
    #expect(agent == headless)

    #expect(session.createNetwork == task.createNetwork && session.connectProxy == task.connectProxy && session.teardown == task.teardown)
    #expect(session.runAgent(proxyIP: "10.99.0.2").contains("ANTHROPIC_API_KEY=\(AgentSandboxPlan.placeholderKey)"))
    #expect(session.promptFile.isEmpty)
    #expect(plan(interactive("/p", task: "hi")).promptFile == Data("hi".utf8))
}

@Test func anInteractiveSessionNeedsATerminalInTheForegroundAndNoJSON() {
    func refusal(json: Bool = false, input: Bool = true, output: Bool = true, foreground: Bool = true) -> String? {
        AgentRunConfig.interactiveRefusal(json: json, stdinIsTerminal: input, stdoutIsTerminal: output, inForeground: foreground)
    }
    #expect(refusal() == nil)
    #expect(refusal(json: true)?.contains("--json") == true)
    #expect(refusal(input: false)?.contains("terminal") == true)
    #expect(refusal(output: false)?.contains("terminal") == true)
    #expect(refusal(foreground: false)?.contains("background") == true)
}

@Test func anInteractiveSessionCannotReachASignInSite() throws {
    let dir = try scratchDir("agent-login").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    var c = interactive(dir.path)
    try c.validate()   // no task needed
    for site in ["claude.ai", "platform.claude.com", "Claude.com"] {
        c.extraHosts = [site]
        #expect(throws: AgentError.self, "\(site)") { try c.validate() }
    }
    c.extraHosts = ["notclaude.com"]
    try c.validate()
    let agent = plan(c).runAgent(proxyIP: "10.99.0.2")
    #expect(agent.contains("DISABLE_LOGIN_COMMAND=1"))
    #expect(AgentRunConfig.defaultTimeout(local: false, interactive: true) == 4 * 3600)
    #expect(AgentRunConfig.defaultTimeout(local: false, interactive: false) == 20 * 60)
}

@Test func anInteractiveSessionReturnsAPatchAndKeepsProxyLinesOffTheScreen() throws {
    let h = try AgentHarness(mode: "edit")
    defer { h.cleanup() }
    let events = AgentEventLog()
    let meta = try h.orchestrator(interactive(h.repo.path)).run { events.add($0) }
    #expect(meta.status == .succeeded)
    #expect(meta.task == "Interactive session")
    #expect(meta.filesChanged == ["hello.txt"])
    #expect(meta.blockedEgress == ["example.com:443"])
    #expect(events.all.allSatisfy { if case .status = $0 { true } else if case .proxyReady = $0 { true } else { false } })
    #expect(try String(contentsOf: h.store.eventsFile(meta.id), encoding: .utf8).contains("egress_deny"))

    let key = try String(contentsOf: h.log.appendingPathComponent("proxy-stdin"), encoding: .utf8)
    #expect(key.hasPrefix("sk-ant-") && !h.everythingOnDisk().contains(key))
    #expect(h.calls.contains("ARGV rm -f noodle-agent-\(meta.id)\n") && h.calls.contains("ARGV network rm noodle-agent-\(meta.id)\n"))
    #expect(!FileManager.default.fileExists(atPath: h.store.workDir(meta.id).path))
    #expect(!FileManager.default.fileExists(atPath: h.repo.appendingPathComponent("hello.txt").path))
}

@Test(arguments: [("budget", AgentRunStatus.budgetExceeded), ("timeout", .timedOut)])
func anInteractiveSessionEndsAtItsLimitWithItsPatch(mode: String, status: AgentRunStatus) throws {
    let h = try AgentHarness(mode: mode)
    defer { h.cleanup() }
    var c = interactive(h.repo.path, task: "start here")
    if mode == "timeout" { c.timeoutSeconds = 2 }
    let started = Date()
    let meta = try h.orchestrator(c).run { _ in }
    #expect(meta.status == status)
    #expect(meta.task == "Interactive session: start here")
    #expect(meta.filesChanged == ["partial.txt"])
    #expect(Date().timeIntervalSince(started) < 20)   // the fake agent would sleep 30 s
    #expect(h.calls.contains("ARGV network rm noodle-agent-\(meta.id)\n"))
}

@Test func leavingWithDockersDetachKeysIsNotASuccess() throws {
    let h = try AgentHarness(mode: "detach")   // docker exits 0 while the container still runs
    defer { h.cleanup() }
    let meta = try h.orchestrator(interactive(h.repo.path)).run { _ in }
    #expect(meta.status == .cancelled)
    #expect(meta.filesChanged == ["hello.txt"])
    #expect(h.calls.contains("ARGV rm -f noodle-agent-\(meta.id)\n"))
}

@Test func theTerminalCommandStaysInTheForegroundGroupAndGetsNoOtherDescriptor() throws {
    let dir = try scratchDir("agent-tty")
    defer { try? FileManager.default.removeItem(at: dir) }
    let open = fcntl(STDERR_FILENO, F_DUPFD, 200)
    defer { close(open) }
    let command = "ps -o pgid= -p $$ > '\(dir.path)/group'; ls /dev/fd > '\(dir.path)/fds'; exit 7"
    let process = try TerminalProcess(executable: "/bin/sh", args: ["-c", command], environment: ["PATH": "/usr/bin:/bin"])
    #expect(process.wait() == 7)
    #expect(process.wait() == 7 && !process.isRunning)
    let group = try String(contentsOf: dir.appendingPathComponent("group"), encoding: .utf8)
    #expect(group.trimmingCharacters(in: .whitespacesAndNewlines) == String(getpgrp()))
    let descriptors = try String(contentsOf: dir.appendingPathComponent("fds"), encoding: .utf8).split(separator: "\n")
    #expect(open >= 200 && !descriptors.contains(Substring(String(open))))
}
