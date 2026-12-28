import Foundation
import NoodleAgent
import Testing

private let openAIKey = "sk-proj-test-test-test-test-test-test"

/// An OpenAI model is run by Codex, through the same sandbox as Claude Code (ADR 0045).
@Suite struct AgentCodexTests {
    private func config(_ folder: String = "/p") -> AgentRunConfig {
        var config = AgentRunConfig(folder: folder, task: "add a greeting file")
        config.model = "gpt-6.2-sol"
        return config
    }

    private func orchestrator(_ h: AgentHarness, key: String = openAIKey) throws -> AgentOrchestrator {
        let source = try #require(AgentKeySource.resolve(for: .codex, environment: ["OPENAI_API_KEY": key], home: "/nonexistent"))
        let made = AgentOrchestrator(config: config(h.repo.path), docker: h.docker, store: h.store, keySource: source)
        made.resolveHost = { $0 == "api.openai.com" ? ["192.0.2.7"] : ["192.0.2.1"] }
        return made
    }

    @Test func theModelDecidesTheAgent() {
        #expect(config().agent == .codex && AgentRunConfig(folder: "/p", task: "t").agent == .claude)
        var local = config()
        local.local = true
        #expect(local.agent == .claude && local.image == AgentSandbox.defaultImage)
        #expect(config().image.contains("codex-\(AgentSandbox.codexVersion)") && config().upstream == "https://api.openai.com")
        #expect(Set(AgentSandbox.codexModels).isDisjoint(with: AgentSandbox.claudeModels))
    }

    @Test func aRunGoesToOpenAIAndGivesBackAPatchAndASummary() throws {
        let h = try AgentHarness(mode: "codex")
        defer { h.cleanup() }
        let events = AgentEventLog()
        let meta = try orchestrator(h).run { events.add($0) }
        #expect(meta.status == .succeeded && meta.filesChanged == ["hello.txt"] && meta.summary == "Added hello.txt." && meta.cliCostUSD == nil)
        #expect(events.all.contains(.tool(name: "Bash", detail: "npm test")) && events.all.contains(.tool(name: "Edit", detail: "hello.txt")))
        #expect(events.all.contains(.text("Added hello.txt.")))

        #expect(try String(contentsOf: h.log.appendingPathComponent("proxy-stdin"), encoding: .utf8) == openAIKey)
        #expect(!h.everythingOnDisk().contains(openAIKey) && !h.calls.contains("CODEX_HOME"))
        #expect(h.calls.contains("OPENAI_API_KEY=\(AgentSandboxPlan.placeholderKey)") && !h.calls.contains("ANTHROPIC_"))
        #expect(h.calls.contains("NOODLE_PROVIDER=openai") && h.calls.contains("192.0.2.7:443") && h.calls.contains("--model gpt-6.2-sol"))
        #expect(h.calls.contains("rm -f noodle-agent-\(meta.id)\n") && h.calls.contains("network rm noodle-agent-\(meta.id)\n"))
    }

    @Test func aRefusalIsToldInItsOwnWords() throws {
        let h = try AgentHarness(mode: "codex-refused")
        defer { h.cleanup() }
        let meta = try orchestrator(h).run { _ in }
        #expect(meta.status == .failed && meta.summary == "the key is not valid")
    }

    @Test func anAnthropicKeyNeverGoesToOpenAI() throws {
        let h = try AgentHarness(mode: "codex")
        defer { h.cleanup() }
        #expect(throws: AgentError.self) { try orchestrator(h, key: "sk-ant-test-0123456789abcdefghij").run { _ in } }
        #expect(!h.calls.contains(" create"))
        // Neither the key command nor Anthropic's variable stands in for a missing key.
        let others = ["NOODLE_AGENT_KEY_COMMAND": "/bin/echo sk-ant-0123456789abcdefghij", "ANTHROPIC_API_KEY": "sk-ant-0123456789abcdefghij"]
        #expect(AgentKeySource.resolve(for: .codex, environment: others, home: "/nonexistent") == nil)
        #expect(AgentKeySource.resolve(for: .claude, environment: others, home: "/nonexistent") != nil)
    }

    @Test func itsOwnSitesAndTheTerminalModeAreRefused() throws {
        let folder = try scratchDir("codex-config").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        try config(folder.path).validate()
        for site in ["api.openai.com", "auth.openai.com", "chatgpt.com"] {
            var config = config(folder.path)
            config.extraHosts = [site]
            #expect(throws: AgentError.self, "\(site)") { try config.validate() }
        }
        var session = config(folder.path)
        session.interactive = true
        #expect(throws: AgentError.self) { try session.validate() }
    }

    @Test func projectInstructionsCanBeLeftOut() {
        var config = config()
        config.projectSettings = false
        let plan = AgentSandboxPlan(runID: "r", config: config, workDir: URL(fileURLWithPath: "/w"), inputDir: URL(fileURLWithPath: "/i"))
        #expect(plan.agentArguments == ["--model", "gpt-6.2-sol", "-c", "model_reasoning_effort=medium", "-c", "project_doc_max_bytes=0"])
    }

    /// The version is written twice: in the image's name and in what npm installs.
    @Test func theImageHasTheVersionItsNameSays() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/agent-sandbox/codex/package.json")
        #expect(try String(contentsOf: package, encoding: .utf8).contains("\"@openai/codex\": \"\(AgentSandbox.codexVersion)\""))
    }
}
