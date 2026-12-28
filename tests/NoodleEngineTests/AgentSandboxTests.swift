import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleAgent

// Non-LLM parts of the agent sandbox. Nothing here calls the API
// or starts a VM: the orchestrator runs against a fake docker CLI that records every call.

private let fakeKey = "sk-ant-test-0123456789abcdefghijklmnop"

/// Runs `cmd` with `dir` as its working directory. The `cd` is part of the command and must succeed,
/// so a git command here can never fall through to the checkout the tests run from.
@discardableResult
private func sh(_ cmd: String, in dir: URL) throws -> String {
    precondition(dir.path.hasPrefix(testFolder.resolvingSymlinksInPath().path), "test shell outside the temp directory: \(dir.path)")
    let quoted = "'" + dir.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let r = try AgentWorkspace.exec("/bin/sh", ["-c", "cd \(quoted) || exit 99; " + cmd], environment: ["PATH": "/usr/bin:/bin", "HOME": dir.path,
        "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"])
    return r.out
}

private func makeRepo() throws -> URL {
    let repo = try scratchDir("repo").resolvingSymlinksInPath()
    try sh("git init -q && printf 'one\\n' > a.txt && printf 'node_modules/\\n' > .gitignore && git add . && git commit -qm init && printf 'dirty\\n' > uncommitted.txt", in: repo)
    return repo
}

private func config(_ folder: URL) -> AgentRunConfig {
    var c = AgentRunConfig(folder: folder.path, task: "add a greeting file")
    c.budgetUSD = 0.5
    return c
}

// MARK: config and plan

@Test func agentConfigRefusesUnsafeOrOversizedRuns() throws {
    let dir = try scratchDir("agent").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    try config(dir).validate()
    var c = config(dir)
    c.memoryMiB = 8192
    #expect(throws: AgentError.self) { try c.validate() }
    c = config(dir); c.cpus = 8
    #expect(throws: AgentError.self) { try c.validate() }
    c = config(dir); c.budgetUSD = 50
    #expect(throws: AgentError.self) { try c.validate() }
    c.allowLargeBudget = true
    try c.validate()
    c = config(dir); c.model = "gpt-5"
    #expect(throws: AgentError.self) { try c.validate() }
    c = config(dir); c.folder = "relative/path"
    #expect(throws: AgentError.self) { try c.validate() }
    c = config(dir); c.folder = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(throws: AgentError.self) { try c.validate() }
    for bad in ["*.example.com", "10.0.0.1", "example.com:443", "api.anthropic.com", "localhost", "http://x.com"] {
        #expect(throws: AgentError.self, "\(bad)") { try AgentRunConfig.validateHost(bad) }
    }
    try AgentRunConfig.validateHost("github.com")
    // The key goes to the upstream: plain http only to a private or loopback address.
    for (up, ok) in [("https://api.anthropic.com", true), ("http://172.17.0.9:8443", true), ("http://127.0.0.1:9", true),
                     ("http://evil.example", false), ("http://8.8.8.8", false), ("http://172.32.0.1", false), ("ftp://10.0.0.1", false)] {
        c = config(dir); c.upstream = up
        if ok { try c.validate() } else { #expect(throws: AgentError.self, "\(up)") { try c.validate() } }
    }
    #expect(parseDuration("20m") == 1200 && parseDuration("90s") == 90 && parseDuration("1h") == 3600 && parseDuration("x") == nil)
    #expect(parseMemoryMiB("2g") == 2048 && parseMemoryMiB("1536m") == 1536)
}

@Test func agentPlanIsolatesNetworkAndMountsOnlyTheCopy() throws {
    var c = AgentRunConfig(folder: "/Users/me/project", task: "t")
    c.extraHosts = ["github.com"]
    let work = URL(fileURLWithPath: "/Users/me/.noodle/agent-runs/r/work")
    let input = URL(fileURLWithPath: "/Users/me/.noodle/agent-runs/r/input")
    let pins = ["pypi.org": ["151.101.0.223"], "github.com": ["140.82.121.4"], "api.anthropic.com": ["160.79.104.10"]]
    let plan = AgentSandboxPlan(runID: "20261113-000000-abcd", config: c, workDir: work, inputDir: input, pins: pins)

    #expect(plan.createNetwork.contains("--internal"))
    // The agent is only on the internal network; the proxy alone reaches the bridge.
    let agent = plan.runAgent(proxyIP: "10.99.0.2")
    #expect(agent.argument(after: "--network") == plan.networkName)
    #expect(agent.filter { $0 == "--network" }.count == 1)
    let proxy = plan.createProxy
    // The proxy starts on the internal network (alias "proxy") and gets the bridge last, so its default route is the bridge.
    #expect(proxy.argument(after: "--network") == plan.networkName)
    #expect(proxy.argument(after: "--network-alias") == "proxy")
    #expect(plan.connectProxy == ["network", "connect", "bridge", plan.proxyName])
    #expect(proxy.contains("-i"))

    // Mounts: the copy read-write, its .git and the task directory read-only, never the original.
    let binds = agent.indices.filter { agent[$0] == "-v" }.map { agent[$0 + 1] }
    #expect(binds == ["\(work.path):/work", "\(work.path)/.git:/work/.git:ro", "\(input.path):/run/noodle:ro"])
    #expect(!agent.joined(separator: " ").contains("/Users/me/project"))

    // Resources and hardening.
    for flag in [["--cpus", "2"], ["--memory", "2048m"], ["--pids-limit", "512"], ["--cap-drop", "ALL"], ["--security-opt", "no-new-privileges"]] {
        #expect(agent.indices.contains { agent[$0] == flag[0] && agent[$0 + 1] == flag[1] }, "\(flag)")
    }
    #expect(agent.contains("--read-only") && proxy.contains("--read-only"))
    #expect(proxy.contains("128m") && proxy.contains("0.5"))

    // Egress and gateway wiring.
    #expect(agent.contains("ANTHROPIC_BASE_URL=http://proxy:8080"))
    #expect(agent.contains("HTTPS_PROXY=http://proxy:3128") && agent.contains("NO_PROXY=proxy"))
    #expect(agent.contains("ANTHROPIC_API_KEY=\(AgentSandboxPlan.placeholderKey)"))
    let hosts = try #require(proxy.first { $0.hasPrefix("NOODLE_ALLOW_HOSTS=") })
    #expect(hosts.contains("pypi.org") && hosts.hasSuffix(",github.com") && !hosts.contains("anthropic"))
    // Hosts that take writes or fetch any origin are never on the default list; npm goes through the read-only mirror.
    let listed = Set(hosts.dropFirst("NOODLE_ALLOW_HOSTS=".count).split(separator: ",").map(String.init))
    for h in ["registry.npmjs.org", "crates.io", "proxy.golang.org", "sum.golang.org"] { #expect(!listed.contains(h), "\(h)") }
    #expect(proxy.contains("NOODLE_NPM_UPSTREAM=https://registry.npmjs.org") && agent.contains("npm_config_registry=http://proxy:4873/"))

    // Guest egress policy: the agent reaches only the proxy's ports; the proxy only the pinned addresses on 443.
    #expect(agent.contains("dev.getnoodle.egress=10.99.0.2:3128,10.99.0.2:8080,10.99.0.2:4873"))
    #expect(proxy.contains("dev.getnoodle.egress=160.79.104.10:443,140.82.121.4:443,151.101.0.223:443"))
    #expect(proxy.contains("NOODLE_PINS=api.anthropic.com=160.79.104.10,github.com=140.82.121.4,pypi.org=151.101.0.223"))
    var test = c
    test.upstream = "http://172.17.0.9:8443"
    let fake = AgentSandboxPlan(runID: "x", config: test, workDir: work, inputDir: input, pins: ["172.17.0.9": ["172.17.0.9"]])
    #expect(fake.proxyEgress == "172.17.0.9:8443")
    test.upstream = "http://10.0.0.5"
    #expect(AgentSandboxPlan(runID: "x", config: test, workDir: work, inputDir: input, pins: ["10.0.0.5": ["10.0.0.5"]]).proxyEgress == "10.0.0.5:80")
    c.registries = false
    c.extraHosts = []
    let closed = AgentSandboxPlan(runID: "x", config: c, workDir: work, inputDir: input)
    #expect(closed.createProxy.contains("NOODLE_ALLOW_HOSTS=") && closed.createProxy.contains("NOODLE_NPM_UPSTREAM="))
    #expect(!closed.runAgent(proxyIP: "10.99.0.2").contains { $0.hasPrefix("npm_config_registry") })

    // Teardown covers every object the plan creates.
    #expect(plan.teardown == [["rm", "-f", plan.agentName], ["rm", "-f", plan.proxyName], ["network", "rm", plan.networkName]])

    // Headless Claude Code flags follow the image; the proxy overrides the entry point.
    #expect(Array(agent.suffix(plan.claudeArguments.count)) == plan.claudeArguments)
    let flags = plan.claudeArguments
    #expect(flags.argument(after: "--max-budget-usd") == "1.00")
    #expect(flags.argument(after: "--disallowedTools") == "WebFetch,WebSearch")
    #expect(flags.argument(after: "--setting-sources") == "project")
    #expect(proxy.suffix(4) == ["--entrypoint", "node", c.image, "/opt/noodle-agent/proxy.mjs"])
    #expect(plan.promptFile == Data("t".utf8))
}

// MARK: key handling

@Test func agentKeyIsValidatedAndNeverDescribed() throws {
    let key = try AgentAPIKey(validating: fakeKey + "\n")
    #expect(String(describing: key) == "<api key redacted>")
    #expect("\(key)".contains("sk-ant") == false)
    #expect(key.stdinLine == Data((fakeKey + "\n").utf8))
    #expect(throws: AgentError.self) { try AgentAPIKey(validating: "") }
    #expect(throws: AgentError.self) { try AgentAPIKey(validating: "two\nlines-of-key-material-here") }
    #expect(throws: AgentError.self) { try AgentAPIKey(validating: "short") }

    let source = AgentKeySource(command: ["/bin/echo", fakeKey])
    #expect(try source.fetch().appears(in: fakeKey))
    #expect(throws: AgentError.self) { try AgentKeySource(command: ["/usr/bin/false"]).fetch() }
    let resolved = AgentKeySource.resolve(environment: ["NOODLE_AGENT_KEY_COMMAND": "/bin/echo hello"], home: "/nonexistent")
    #expect(resolved?.command == ["/bin/echo", "hello"])
}

@Test func agentKeyComesFromTheCommandThenTheEnvironmentAndIsNeverDescribed() throws {
    let env = AgentKeySource.resolve(environment: ["ANTHROPIC_API_KEY": fakeKey, "PATH": "/nonexistent"], home: "/nonexistent")
    let source = try #require(env)
    #expect(!"\(source)".contains("sk-ant") && !String(reflecting: source).contains("sk-ant"))
    #expect(try source.fetch().appears(in: fakeKey))
    let command = AgentKeySource.resolve(environment: ["ANTHROPIC_API_KEY": fakeKey, "NOODLE_AGENT_KEY_COMMAND": "/bin/echo other-key-0123456789abcdef"], home: "/nonexistent")
    #expect(try command?.fetch().appears(in: "other-key-0123456789abcdef") == true)
}

@Test func dockerChildrenNeverInheritAnthropicVariables() {
    let docker = DockerCLI(executable: "/usr/bin/true", socketPath: "/tmp/n.sock",
                           base: ["ANTHROPIC_API_KEY": fakeKey, "CLAUDE_CODE_OAUTH_TOKEN": "x", "NOODLE_AGENT_KEY_COMMAND": "y", "PATH": "/bin", "DOCKER_CONTEXT": "z"])
    #expect(docker.environment == ["PATH": "/bin", "DOCKER_HOST": "unix:///tmp/n.sock"])
}

// MARK: workspace

@Test func applyKeepsTheUsersUnstagedEditsAndStagesOnlyNewFiles() throws {
    let repo = try makeRepo()
    let run = try scratchDir("run-dirty").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: repo); try? FileManager.default.removeItem(at: run) }
    _ = try sh("printf 'dirty\\n' >> a.txt", in: repo)
    let ws = AgentWorkspace(source: repo, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    let base = try ws.prepare()
    try "one\ndirty\ntwo\n".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try "hi\n".write(to: ws.work.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
    let (patch, _) = try ws.diff(from: base, to: try ws.snapshot("after"))
    try patch.write(to: run.appendingPathComponent("p.patch"))
    _ = try applyAgentPatch(run.appendingPathComponent("p.patch"), to: repo)
    #expect(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8) == "one\ndirty\ntwo\n")
    #expect(try sh("git diff --cached --name-only", in: repo) == "hello.txt")
    ws.remove()
}

@Test func agentWorkspaceCopiesWithoutTouchingTheOriginalAndDiffs() throws {
    let repo = try makeRepo()
    let run = try scratchDir("run").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: repo); try? FileManager.default.removeItem(at: run) }
    let originalStatus = try sh("git status --porcelain", in: repo)
    let ws = AgentWorkspace(source: repo, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    let base = try ws.prepare()
    #expect(FileManager.default.fileExists(atPath: ws.work.appendingPathComponent("uncommitted.txt").path))

    try "two\n".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try "hi\n".write(to: ws.work.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(at: ws.work.appendingPathComponent("node_modules/x"), withIntermediateDirectories: true)
    try "junk".write(to: ws.work.appendingPathComponent("node_modules/x/i.js"), atomically: true, encoding: .utf8)
    let (patch, files) = try ws.diff(from: base, to: try ws.snapshot("after"))
    #expect(files.sorted() == ["a.txt", "hello.txt"])
    #expect(!String(decoding: patch, as: UTF8.self).contains("uncommitted"))

    // The original is unchanged: same status, same index, no new files.
    #expect(try sh("git status --porcelain", in: repo) == originalStatus)
    #expect(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
    #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("hello.txt").path))

    try patch.write(to: run.appendingPathComponent("p.patch"))
    // A file whose stat info changed but whose contents did not (as after the e2e digest) must still take the patch.
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: repo.appendingPathComponent("a.txt").path)
    _ = try applyAgentPatch(run.appendingPathComponent("p.patch"), to: repo)
    #expect(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8) == "two\n")
    #expect(try String(contentsOf: repo.appendingPathComponent("hello.txt"), encoding: .utf8) == "hi\n")
    #expect(try sh("git log --oneline | wc -l", in: repo).trimmingCharacters(in: .whitespaces) == "1")
    ws.remove()
    #expect(!FileManager.default.fileExists(atPath: ws.work.path))
}

@Test func agentWorkspaceHandlesFoldersWithoutGitAndWorktreePointers() throws {
    let plain = try scratchDir("plain").resolvingSymlinksInPath()
    let run = try scratchDir("run").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: plain); try? FileManager.default.removeItem(at: run) }
    try "x\n".write(to: plain.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
    try "gitdir: /somewhere/else/.git/worktrees/w\n".write(to: plain.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let ws = AgentWorkspace(source: plain, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    let base = try ws.prepare()
    var isDir: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: ws.work.appendingPathComponent(".git").path, isDirectory: &isDir) && isDir.boolValue)
    try "y\n".write(to: ws.work.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
    #expect(try ws.diff(from: base, to: ws.snapshot("after")).files == ["notes.md"])
    // The pointer file in the original is still a file.
    #expect(try String(contentsOf: plain.appendingPathComponent(".git"), encoding: .utf8).hasPrefix("gitdir:"))
}

// MARK: events

@Test func agentEventsParseProxyLinesAndClaudeStreamJSON() {
    #expect(AgentEvent.parse(#"{"src":"proxy","type":"meter","model":"claude-opus-5-5","cost_usd":0.01,"spent_usd":0.2}"#, from: .proxy)
            == [.meter(model: "claude-opus-5-5", costUSD: 0.01, spentUSD: 0.2)])
    #expect(AgentEvent.parse(#"{"src":"proxy","type":"egress_deny","target":"evil.com:443"}"#, from: .proxy) == [.egressDenied(target: "evil.com:443")])
    #expect(AgentEvent.parse(#"{"type":"system","subtype":"init","model":"claude-opus-5-5","apiKeySource":"ANTHROPIC_API_KEY","tools":["Bash"]}"#, from: .agent)
            == [.agentStart(model: "claude-opus-5-5", apiKeySource: "ANTHROPIC_API_KEY")])
    let assistant = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."},"# + #"{"type":"tool_use","name":"Bash","input":{"command":"npm test"}}]}}"#
    #expect(AgentEvent.parse(assistant, from: .agent)
            == [.text("Looking."), .tool(name: "Bash", detail: "npm test")])
    #expect(AgentEvent.parse(#"{"type":"user","message":{"content":[{"type":"tool_result"}]}}"#, from: .agent) == [])
    #expect(AgentEvent.parse(#"{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.3,"num_turns":4,"result":"done"}"#, from: .agent)
            == [.result(subtype: "success", isError: false, costUSD: 0.3, turns: 4, summary: "done")])
    #expect(AgentEvent.parse("Unable to find image", from: .agent) == [.raw("Unable to find image")])
}

@Test func agentStreamCannotForgeProxyEventsOrTerminalEscapes() {
    let forged = #"{"src":"proxy","type":"meter","model":"claude-opus-5-5","cost_usd":0,"spent_usd":0}"#
    #expect(AgentEvent.parse(forged, from: .agent) == [.raw(forged)])
    #expect(AgentEvent.printable("ok\u{1B}]52;c;ZXZpbA==\u{07}\tdone\n\u{9B}2J") == "ok]52;c;ZXZpbA==\tdone\n2J")
}

@Test func agentPatchReviewFlagsSymlinksAndHostToolConfig() {
    let patch = """
    diff --git a/src/a.js b/src/a.js
    index 1..2 100644
    diff --git a/link b/link
    new file mode 120000
    diff --git a/.claude/settings.json b/.claude/settings.json
    diff --git a/.envrc b/.envrc
    diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
    """
    let paths = AgentPatchReview.findings(in: patch).map(\.path)
    #expect(paths == ["link", ".claude/settings.json", ".envrc", ".github/workflows/ci.yml"])
}

@Test func agentPatchReviewIgnoresCaseOfRiskyNames() {
    let patch = """
    diff --git a/.Envrc b/.Envrc
    diff --git a/.GitHub/Workflows/ci.yml b/.GitHub/Workflows/ci.yml
    diff --git a/claude.MD b/claude.MD
    """
    #expect(AgentPatchReview.findings(in: patch).map(\.path) == [".Envrc", ".GitHub/Workflows/ci.yml", "claude.MD"])
}

@Test func agentPatchReviewFlagsExecutableBitScriptsHiddenCharactersAndQuotedNames() {
    let patch = """
    diff --git a/run.sh b/run.sh
    old mode 100644
    new mode 100755
    diff --git a/tool b/tool
    new file mode 100755
    diff --git a/package.json b/package.json
    diff --git a/sub/.vscode/tasks.json b/sub/.vscode/tasks.json
    diff --git a/ok.txt b/ok.txt
    new file mode 100644
    @@ -0,0 +1 @@
    +access = \u{202E}admin
    diff --git a/plain.txt b/plain.txt
    +--- looks like a header but is not hidden
    diff --git "a/.github/workflows/x\"y.yml" "b/.github/workflows/x\"y.yml"
    """
    let found = AgentPatchReview.findings(in: patch)
    #expect(found.map(\.path) == ["run.sh", "tool", "package.json", "sub/.vscode/tasks.json", "ok.txt", ".github/workflows/x\"y.yml"])
    #expect(found.first { $0.path == "ok.txt" }?.reason.contains("invisible") == true)
}

@Test func agentDiffDisplayShowsEscapesAndHiddenCharactersInsteadOfActingOnThem() {
    let shown = AgentPatchReview.display(Data("+a\u{1B}[2J\r\u{202E}b\tc\n".utf8))
    #expect(shown == "+a<U+001B>[2J<U+000D><U+202E>b\tc\n")
}

@Test func applyUsesTheReviewedBytesAndRefusesAnEditedFile() throws {
    let repo = try makeRepo()
    let run = try scratchDir("run-edited").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: repo); try? FileManager.default.removeItem(at: run) }
    let ws = AgentWorkspace(source: repo, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    let base = try ws.prepare()
    try "agent\n".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let (patch, _) = try ws.diff(from: base, to: try ws.snapshot("after"))
    // The user saves a different change to the same line after the copy: nothing is overwritten.
    try "mine\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    #expect(throws: AgentError.self) { _ = try applyAgentPatch(patch, to: repo) }
    #expect(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8) == "mine\n")
    ws.remove()
}

@Test func applyReachesAFolderInsideARepositoryAndRefusesAConflictWithoutTouchingIt() throws {
    let repo = try makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    let web = repo.appendingPathComponent("web")
    try sh("mkdir web && printf 'one\\n' > web/b.txt && git add web && git commit -qm web", in: repo)
    let patch = Data("""
    diff --git a/b.txt b/b.txt
    --- a/b.txt
    +++ b/b.txt
    @@ -1 +1 @@
    -one
    +two
    diff --git a/new.txt b/new.txt
    new file mode 100644
    --- /dev/null
    +++ b/new.txt
    @@ -0,0 +1 @@
    +hi

    """.utf8)
    _ = try applyAgentPatch(patch, to: web)
    #expect(try String(contentsOf: web.appendingPathComponent("b.txt"), encoding: .utf8) == "two\n")
    #expect(try sh("git diff --cached --name-only", in: repo) == "web/b.txt\nweb/new.txt")
    // A different committed edit to the same line: refused, no conflict markers.
    try sh("git reset -q && rm web/new.txt && printf 'mine\\n' > web/b.txt && git commit -qam mine", in: repo)
    #expect(throws: AgentError.self) { _ = try applyAgentPatch(patch, to: web) }
    #expect(try String(contentsOf: web.appendingPathComponent("b.txt"), encoding: .utf8) == "mine\n")
}

@Test func applyOfAMovedFileThatCannotBeWrittenKeepsTheOriginal() throws {
    let repo = try makeRepo()
    let run = try scratchDir("run-moved").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: repo); try? FileManager.default.removeItem(at: run) }
    let ws = AgentWorkspace(source: repo, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    let base = try ws.prepare()
    try FileManager.default.moveItem(at: ws.work.appendingPathComponent("a.txt"), to: ws.work.appendingPathComponent("b.txt"))
    let (patch, _) = try ws.diff(from: base, to: try ws.snapshot("after"))
    // The user already has a b.txt, so the new file cannot be written; the original must stay too.
    try "theirs\n".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
    #expect(throws: AgentError.self) { _ = try applyAgentPatch(patch, to: repo) }
    #expect(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
    #expect(try String(contentsOf: repo.appendingPathComponent("b.txt"), encoding: .utf8) == "theirs\n")
    ws.remove()
}

@Test(arguments: [("proxy.mjs", "PRICES", AgentSandbox.claudeModels + [AgentSandbox.defaultModel]), ("openai.mjs", "OPENAI_PRICES", AgentSandbox.codexModels)])
func gatewayPriceTableCoversEveryModelTheCLIOffers(file: String, table: String, models: [String]) throws {
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tools/agent-sandbox/\(file)")
    let body = try String(contentsOf: script, encoding: .utf8)
    let start = try #require(body.range(of: "export const \(table) = {")).upperBound
    let end = try #require(body[start...].range(of: "\n};")).lowerBound
    let priced = Set(body[start..<end].matches(of: /(?m)^\s*"([^"]+)":/).map { String($0.1) })
    #expect(priced == Set(models))
}

@Test func agentWorkspaceReplacesASymlinkedGitDirectory() throws {
    let other = try makeRepo()
    let folder = try scratchDir("symlinked").resolvingSymlinksInPath()
    let run = try scratchDir("run").resolvingSymlinksInPath()
    defer { for d in [other, folder, run] { try? FileManager.default.removeItem(at: d) } }
    try "x\n".write(to: folder.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(".git"), withDestinationURL: other.appendingPathComponent(".git"))
    let before = try sh("git count-objects -v | head -1; cat .git/info/exclude 2>/dev/null | wc -l", in: other)
    let ws = AgentWorkspace(source: folder, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    let base = try ws.prepare()
    let type = try FileManager.default.attributesOfItem(atPath: ws.work.appendingPathComponent(".git").path)[.type] as? FileAttributeType
    #expect(type == .typeDirectory)
    try "y\n".write(to: ws.work.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
    #expect(try ws.diff(from: base, to: ws.snapshot("after")).files == ["f.txt"])
    // The other repository's object store and excludes are untouched.
    #expect(try sh("git count-objects -v | head -1; cat .git/info/exclude 2>/dev/null | wc -l", in: other) == before)
}

@Test func agentWorkspaceRefusesAConfigChangedDuringTheRun() throws {
    let repo = try makeRepo()
    let run = try scratchDir("run").resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: repo); try? FileManager.default.removeItem(at: run) }
    let ws = AgentWorkspace(source: repo, work: run.appendingPathComponent("work"), scratch: run.appendingPathComponent("index"))
    _ = try ws.prepare()
    let config = ws.work.appendingPathComponent(".git/config")
    try ((try String(contentsOf: config, encoding: .utf8)) + "[core]\n\tfsmonitor = touch /tmp/pwned\n").write(to: config, atomically: true, encoding: .utf8)
    #expect(throws: AgentError.self) { _ = try ws.snapshot("after") }
}

// MARK: orchestrator against a fake docker

/// A docker stand-in. Logs argv and environment per call; `start -ai` stores stdin; `run` acts as the agent.
private let fakeDocker = #"""
#!/bin/bash
log="$FAKE_LOG"
{ printf 'ARGV'; printf ' %q' "$@"; printf '\n'; env | sed 's/^/ENV /'; } >> "$log/calls"
case "$1 $2" in
  "image inspect") echo sha256:fake; exit 0 ;;
  "network create"|"network connect"|"network rm") exit 0 ;;
esac
case "$1" in
  create) echo cid; exit 0 ;;
  inspect) [[ "$FAKE_MODE $*" == detach*State.Running* ]] && { echo true; exit 0; }
    echo 10.99.0.2 10.99.0.1; exit 0 ;;
  exec) echo "${FAKE_PROBE:-EPERM}"; exit 0 ;;
  rm) touch "$log/removed-$3"; exit 0 ;;
  start)
    IFS= read -r line; printf '%s' "$line" > "$log/proxy-stdin"
    echo '{"src":"proxy","type":"ready","allow_hosts":["registry.npmjs.org"],"limit_usd":0.5}'
    if [ "$FAKE_MODE" = budget ]; then
      while [ ! -f "$log/agent-started" ]; do sleep 0.05; done
      echo '{"src":"proxy","type":"meter","model":"claude-opus-5-5","cost_usd":0.6,"spent_usd":0.6,"limit_usd":0.5}'
    fi
    echo '{"src":"proxy","type":"egress_deny","target":"example.com:443"}'
    exec sleep 30 ;;
  run)
    work=""; prev=""
    for a in "$@"; do
      if [ "$prev" = "-v" ] && [[ "$a" == *:/work ]]; then work="${a%:/work}"; fi
      prev="$a"
    done
    touch "$log/agent-started"
    case "$FAKE_MODE" in
      edit|oauth|detach)
        src=ANTHROPIC_API_KEY; [ "$FAKE_MODE" = oauth ] && src=claude.ai
        echo '{"type":"system","subtype":"init","model":"claude-opus-5-5","apiKeySource":"'$src'"}'
        [ "$FAKE_MODE" = oauth ] && exec sleep 30
        printf 'hello\n' > "$work/hello.txt"
        echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/work/hello.txt"}}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.02,"num_turns":2,"result":"added hello.txt"}'
        exit 0 ;;
      budget|timeout)
        printf 'partial\n' > "$work/partial.txt"
        exec sleep 30 ;;
      fail) exit 3 ;;
      codex|codex-refused)
        echo '{"type":"thread.started","thread_id":"t"}'
        echo '{"type":"item.started","item":{"id":"1","type":"command_execution","command":"/bin/bash -lc '"'npm test'"'","status":"in_progress"}}'
        if [ "$FAKE_MODE" = codex-refused ]; then
          echo '{"type":"turn.failed","error":{"message":"{\"error\":{\"message\":\"the key is not valid\"}}"}}'; exit 1
        fi
        printf 'hello\n' > "$work/hello.txt"
        echo '{"type":"item.completed","item":{"id":"2","type":"file_change","changes":[{"path":"/work/hello.txt","kind":"add"}],"status":"completed"}}'
        echo '{"type":"item.completed","item":{"id":"3","type":"agent_message","text":"Added hello.txt."}}'
        echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
        exit 0 ;;
    esac ;;
esac
exit 0
"""#

struct AgentHarness {
    let root: URL, repo: URL, log: URL, noodle: URL
    let docker: DockerCLI
    let store: AgentRunStore

    init(mode: String, probe: String = "EPERM") throws {
        root = try scratchDir("orch").resolvingSymlinksInPath()
        repo = try makeRepo()
        log = root.appendingPathComponent("log"); noodle = root.appendingPathComponent("noodle-home")
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        let exe = root.appendingPathComponent("docker")
        try fakeDocker.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        // The caller's environment carries a key on purpose: it must not reach any docker call.
        docker = DockerCLI(executable: exe.path, socketPath: "/tmp/fake.sock",
                           base: ["PATH": "/usr/bin:/bin", "FAKE_LOG": log.path, "FAKE_MODE": mode, "FAKE_PROBE": probe, "ANTHROPIC_API_KEY": fakeKey, "OPENAI_API_KEY": fakeKey, "CODEX_HOME": "/Users/me/.codex"])
        store = AgentRunStore(noodleRoot: noodle)
    }

    func orchestrator(_ c: AgentRunConfig) -> AgentOrchestrator {
        let o = AgentOrchestrator(config: c, docker: docker, store: store, keySource: AgentKeySource(command: ["/bin/echo", fakeKey]))
        o.resolveHost = { _ in ["192.0.2.1"] }
        return o
    }

    var calls: String { (try? String(contentsOf: log.appendingPathComponent("calls"), encoding: .utf8)) ?? "" }

    func everythingOnDisk() -> String {
        var all = calls
        if let e = FileManager.default.enumerator(at: noodle, includingPropertiesForKeys: nil) {
            for case let f as URL in e { all += (try? String(contentsOf: f, encoding: .utf8)) ?? "" }
        }
        return all
    }

    func cleanup() { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: repo) }
}

final class AgentEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AgentEvent] = []
    func add(_ e: AgentEvent) { lock.withLock { items.append(e) } }
    var all: [AgentEvent] { lock.withLock { items } }
}

@Test func agentRunPassesTheKeyOnlyOverStdinAndReturnsAPatch() throws {
    let h = try AgentHarness(mode: "edit")
    defer { h.cleanup() }
    let events = AgentEventLog()
    let meta = try h.orchestrator(config(h.repo)).run { events.add($0) }

    #expect(meta.status == .succeeded)
    #expect(meta.filesChanged == ["hello.txt"])
    #expect(meta.blockedEgress == ["example.com:443"])
    #expect(meta.cliCostUSD == 0.02)
    let patch = try String(contentsOf: h.store.patchFile(meta.id), encoding: .utf8)
    #expect(patch.contains("+hello"))
    #expect(events.all.contains(.tool(name: "Write", detail: "/work/hello.txt")))

    // The key went to the proxy's stdin and nowhere else: not argv, env, meta, events or the patch.
    #expect(try String(contentsOf: h.log.appendingPathComponent("proxy-stdin"), encoding: .utf8) == fakeKey)
    #expect(!h.everythingOnDisk().contains(fakeKey))
    #expect(!h.calls.contains("ANTHROPIC_API_KEY=sk-"))
    // The guest egress policy rides on both containers: the agent's names the proxy's inspected address.
    // The fake docker logs argv with `printf %q`, which escapes commas.
    #expect(h.calls.replacingOccurrences(of: "\\,", with: ",").contains("dev.getnoodle.egress=10.99.0.2:3128,10.99.0.2:8080,10.99.0.2:4873"))
    #expect(h.calls.contains("dev.getnoodle.egress=192.0.2.1:443"))

    // Teardown: both containers and the network removed, workspace copy deleted, original untouched.
    #expect(h.calls.contains("ARGV rm -f noodle-agent-\(meta.id)\n"))
    #expect(h.calls.contains("ARGV rm -f noodle-agent-\(meta.id)-proxy\n"))
    #expect(h.calls.contains("ARGV network rm noodle-agent-\(meta.id)\n"))
    #expect(!FileManager.default.fileExists(atPath: h.store.workDir(meta.id).path))
    #expect(!FileManager.default.fileExists(atPath: h.repo.appendingPathComponent("hello.txt").path))
    #expect(try h.store.load(meta.id).status == .succeeded)
}

@Test func agentRunIsKilledWhenTheGatewayReportsTheBudgetSpent() throws {
    let h = try AgentHarness(mode: "budget")
    defer { h.cleanup() }
    let started = Date()
    let meta = try h.orchestrator(config(h.repo)).run { _ in }
    #expect(meta.status == .budgetExceeded)
    #expect(meta.gatewaySpentUSD == 0.6)
    #expect(Date().timeIntervalSince(started) < 15)   // the fake agent would sleep 30 s
    // Partial work still comes back for review.
    #expect(meta.filesChanged == ["partial.txt"])
    #expect(h.calls.contains("ARGV rm -f noodle-agent-\(meta.id)\n"))
    #expect(h.calls.contains("ARGV network rm noodle-agent-\(meta.id)\n"))
}

@Test func agentRunStopsAtTheWallClockCap() throws {
    let h = try AgentHarness(mode: "timeout")
    defer { h.cleanup() }
    var c = config(h.repo)
    c.timeoutSeconds = 1
    let started = Date()
    let meta = try h.orchestrator(c).run { _ in }
    #expect(meta.status == .timedOut)
    #expect(Date().timeIntervalSince(started) < 15)
    #expect(h.calls.contains("ARGV network rm noodle-agent-\(meta.id)\n"))
}

@Test func agentRunTearsDownWhenTheAgentFailsAndAllowsOneRunAtATime() throws {
    let h = try AgentHarness(mode: "fail")
    defer { h.cleanup() }
    let held = try h.store.lock()
    #expect(throws: AgentError.self) { _ = try h.orchestrator(config(h.repo)).run { _ in } }
    held.release()
    let meta = try h.orchestrator(config(h.repo)).run { _ in }
    #expect(meta.status == .failed && meta.agentExitCode == 3)
    #expect(h.calls.contains("ARGV rm -f noodle-agent-\(meta.id)-proxy\n"))
    #expect(!FileManager.default.fileExists(atPath: h.store.workDir(meta.id).path))
}

@Test func agentRunStopsWhenClaudeCodeIsNotUsingTheAPIKey() throws {
    let h = try AgentHarness(mode: "oauth")
    defer { h.cleanup() }
    let started = Date()
    let meta = try h.orchestrator(config(h.repo)).run { _ in }
    #expect(meta.status == .failed)
    #expect(meta.note?.contains("apiKeySource claude.ai") == true)
    #expect(Date().timeIntervalSince(started) < 15)
    #expect(h.calls.contains("ARGV network rm noodle-agent-\(meta.id)\n"))
}

@Test func agentRunStopsWhenTheEngineIgnoresTheEgressPolicy() throws {
    let h = try AgentHarness(mode: "edit", probe: "ECONNREFUSED")
    defer { h.cleanup() }
    #expect(throws: AgentError.self) { _ = try h.orchestrator(config(h.repo)).run { _ in } }
    #expect(!h.calls.contains("ARGV run "))
    #expect(h.calls.contains("ARGV network rm "))
}

@Test func agentRunRefusesWithoutAnImageOrKeyBeforeCreatingAnything() throws {
    let h = try AgentHarness(mode: "edit")
    defer { h.cleanup() }
    let o = AgentOrchestrator(config: config(h.repo), docker: h.docker, store: h.store, keySource: AgentKeySource(command: ["/usr/bin/false"]))
    #expect(throws: AgentError.self) { _ = try o.run { _ in } }
    #expect(!h.calls.contains("network create"))
    #expect(h.store.list().isEmpty)
}

@Test func noAgentReachesACloudModelWhenTheCompanyTurnedItOff() throws {
    let h = try AgentHarness(mode: "edit")
    defer { h.cleanup() }
    CompanySettings.$testing.withValue(CompanySettings { $0 == .cloudAI ? true : nil }) {
        #expect(throws: CompanyRefusal.cloudAI) { _ = try h.orchestrator(config(h.repo)).run { _ in } }
    }
    #expect(!h.calls.contains("network create") && h.store.list().isEmpty)
}

@Test func aRiskyFileAfterACRLFFileIsStillFlagged() {
    let patch = "diff --git a/notes.txt b/notes.txt\n--- a/notes.txt\n+++ b/notes.txt\n@@ -1 +1 @@\n-a\r\n+b\r\n"
        + "diff --git a/.husky/pre-commit b/.husky/pre-commit\nnew file mode 100755\n"
    let findings = AgentPatchReview.findings(in: patch)
    #expect(findings.map(\.path) == [".husky/pre-commit", ".husky/pre-commit"])
    #expect(findings.last?.reason == "becomes executable")
}

@Test func aPatchCannotHideFromTheReview() {
    func reasons(_ patch: String) -> [String] { AgentPatchReview.findings(in: patch).map { "\($0.path): \($0.reason)" } }
    let hidden = "added line with invisible or direction-changing characters", tools = "runs or configures tools on your Mac"
    // APFS opens these as .husky and package.json.
    #expect(reasons("diff --git a/.hu\u{17F}ky/pre-commit b/.hu\u{17F}ky/pre-commit\n") == [".hu\u{17F}ky/pre-commit: \(tools)"])
    #expect(reasons("diff --git a/pac\u{212A}age.json b/pac\u{212A}age.json\n").count == 1)
    let start = "diff --git a/a.c b/a.c\n--- a/a.c\n+++ b/a.c\n@@ -0,0 +1 @@\n"
    #expect(reasons(start + "+++i; // \u{202E}\n") == ["a.c: \(hidden)"])   // the source line is "++i; ..."
    #expect(reasons(start + "+\u{200D}x\n") == ["a.c: \(hidden)"])          // plus and joiner are one Character
    #expect(reasons(start + "+plain\n").isEmpty)
    #expect(reasons("diff --git a/\u{301}x b/\u{301}x\nnew file mode 100755\n") == ["\u{301}x: becomes executable"])
    #expect(reasons("diff --git a/a\u{200B}b b/a\u{200B}b\n") == ["a\u{200B}b: name has invisible or direction-changing characters"])
    #expect(reasons("diff --git nonsense\nnew file mode 100755\n").count == 2)
    #expect(reasons("diff --git a/x.txt b/x.txt\nGIT binary patch\n") == ["x.txt: binary change, its content is not shown"])
}

@Suite struct AgentAllowedSitesTests {
    @Test func sitesBelongToOneProjectAndLiveOutsideIt() throws {
        let fm = FileManager.default, root = testFolder.appendingPathComponent("agent-sites-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let (one, two) = (root.appendingPathComponent("one"), root.appendingPathComponent("two"))
        for folder in [one, two] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let sites = AgentAllowedSites(noodleRoot: root)
        try sites.allow("API.example.org", for: one)
        try sites.allow("api.example.org", for: one)
        #expect(try sites.hosts(for: one) == ["api.example.org"])
        #expect(try sites.hosts(for: two).isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: one.path).isEmpty)
        #expect(throws: AgentError.self) { try sites.allow("*.example.org", for: one) }
        #expect(throws: AgentError.self) { try sites.allow("api.anthropic.com", for: one) }
        #expect(try sites.remove("api.example.org", for: one))
        #expect(try sites.hosts(for: one).isEmpty)
        // A damaged list stops the change instead of wiping the other projects.
        try Data("nope".utf8).write(to: root.appendingPathComponent("agent-allowed-sites.json"))
        #expect(throws: AgentError.self) { try sites.allow("example.org", for: two) }
    }

    @Test func onlyRealNamesAreOffered() {
        let found = AgentAllowedSites.offers(["example.org:443", "example.org:443", "example.com:22", "1.2.3.4:443", "a.b;rm -rf:443", "x.api.anthropic.com:443"])
        #expect(found.sites == ["example.org"])
        #expect(found.others.count == 4)
        let failed = AgentAllowedSites.offers(["git.example.org:443", "example.org:443"], allowed: ["git.example.org"])
        #expect(failed.sites == ["example.org"] && failed.refused == ["git.example.org"])
    }
}

@Test func aLocalModelThatCannotDoATaskIsRefusedWithTheReason() throws {
    let folder = try scratchDir("local-model")
    defer { try? FileManager.default.removeItem(at: folder) }
    let docker = DockerCLI(executable: "/usr/bin/false", socketPath: "/nowhere", base: [:])
    func refusal(_ script: String, stopped: Bool = false) throws -> String {
        let noodle = folder.appendingPathComponent(UUID().uuidString)
        try "#!/bin/sh\n\(script)\n".write(to: noodle, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: noodle.path)
        do { _ = try AgentLocalModel.connect("small", noodle: noodle.path, image: "i", docker: docker) { stopped } } catch { return error.localizedDescription }
        return ""
    }
    let tooBig = try refusal(#"[ "$2" = status ] && { echo '{"phase":"stopped"}'; exit; }; echo 'noodle: small needs 9 GB' >&2; exit 1"#)
    #expect(tooBig == "the model could not start: small needs 9 GB")
    #expect(try refusal(#"echo '{"phase":"ready","model":"small","contextTokens":8192}'"#).contains("only 8192 tokens"))
    // Ready with room: it goes on to ask the engine, which is not there.
    #expect(try refusal(#"[ "$2" = status ] || exit 1; echo '{"phase":"ready","model":"small","contextTokens":32768}'"#).contains("how containers reach"))
    #expect(try refusal("exec sleep 30", stopped: true).contains("stopped"))
}

@Test func aLocalRunReachesOnlyTheModelRunnerAndCarriesNoPriceOrSecret() throws {
    var config = AgentRunConfig(folder: "/p", task: "x")
    (config.model, config.local, config.registries, config.upstream) = ("hf.co/unsloth/gemma-GGUF:Q4_K_M", true, false, "http://host.docker.internal:52434")
    let plan = AgentSandboxPlan(runID: "r", config: config, workDir: URL(fileURLWithPath: "/w"), inputDir: URL(fileURLWithPath: "/i"),
                                pins: ["host.docker.internal": ["192.168.64.1"]])
    #expect(plan.proxyEgress == "192.168.64.1:52434")
    #expect(plan.createProxy.contains("NOODLE_LOCAL_MODEL=hf.co/unsloth/gemma-GGUF:Q4_K_M"))
    #expect(!plan.claudeArguments.contains("--max-budget-usd") && plan.claudeArguments.contains("Bash,Read,Edit,Write,Glob,Grep"))
    // The upstream is filled in after validation.
    (config.folder, config.upstream) = (testFolder.path, AgentSandbox.modelUpstream)
    #expect(throws: Never.self) { try config.validate() }
    config.model = "--help"
    #expect(throws: AgentError.self) { try config.validate() }
    #expect(AgentLocalModel.address(in: "127.0.0.1\tlocalhost\n192.168.64.1\thost.docker.internal gateway\n") == "192.168.64.1")
    #expect(AgentLocalModel.address(in: "8.8.8.8 host.docker.internal") == nil)
}
