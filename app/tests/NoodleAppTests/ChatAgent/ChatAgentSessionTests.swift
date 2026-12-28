import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// The session with a fake container: approvals, limits, Stop, and what the container is made with.
@MainActor @Suite struct ChatAgentSessionTests {
    /// Runs a call and answers the approval as soon as it appears.
    private func run(_ session: ChatAgentSession, _ request: ModelToolRequest, allow: Bool?) async throws -> Result<String, Error> {
        let task = Task { try await session.run(request).summary }
        if let allow {
            try await reached { session.pending != nil }
            session.decide(allow)
        }
        return await task.result
    }

    @Test func defaultAsksForWritesAndDeniedStepsNeverRun() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(session.level == .writes)
        let denied = try await run(session, ChatAgentFixture.request("run_command", ["command": "rm -rf src"]), allow: false)
        #expect(throws: ModelToolError.self) { try denied.get() }
        #expect(await fake.execs.isEmpty)
        // Read-only commands run without asking.
        _ = try await run(session, ChatAgentFixture.request("run_command", ["command": "ls"]), allow: nil)
        #expect(await fake.execs.last == ["timeout", "-s", "KILL", "60", "sh", "-c", "ls"])
    }

    @Test func rememberedAnswersDecideBeforeTheLevelDoes() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        let rules = ToolRules(home: nil), folder = try #require(session.folder).path
        session.rules = rules
        func command(_ text: String) -> ModelToolRequest { ChatAgentFixture.request("run_command", ["command": text]) }
        // Always, given on the card, covers the same command afterwards.
        let task = Task { try await session.run(command("npm test")).summary }
        try await reached { session.pending != nil }
        #expect(session.pending?.always == .command(["npm", "test"]))
        session.decide(.always)
        _ = try await task.value
        _ = try await session.run(command("npm test --watch"))
        #expect(rules.answer(command: "npm test", in: folder) == .allow)
        // Never and Ask win even when Agent runs freely.
        session.level = .free
        rules.set(.never, .command(["git", "push"]), in: ToolRule.everywhere)
        rules.set(.ask, .agentWrite, in: folder)
        let before = await fake.execs.count
        await #expect(throws: ModelToolError.self) { try await session.run(command("ls && git push")) }
        #expect(await fake.execs.count == before && session.pending == nil)
        let write = try await run(session, ChatAgentFixture.request("write_file", ["path": "a.txt", "content": "x"]), allow: false)
        #expect(throws: ModelToolError.self) { try write.get() }
    }

    @Test func writesGoThroughTheContainerInChunks() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        session.level = .free
        let content = String(repeating: "x", count: 100_000)
        _ = try await session.run(ChatAgentFixture.request("write_file", ["path": "big.txt", "content": content]))
        let writes = await fake.execs
        #expect(writes.count == 3)
        #expect(writes.allSatisfy { $0.first == "sh" && $0[5] == "/work/big.txt" })
        let joined = writes.map { $0[4] }.joined()
        #expect(Data(base64Encoded: joined) == Data(content.utf8))
    }

    @Test func limitsAreStated() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ChatAgentFixture.ready(fake, limits: ChatAgentLimits(commandSeconds: 0, outputBytes: 10, steps: 2))
        defer { try? FileManager.default.removeItem(at: root) }
        session.level = .free
        await fake.setAnswer { _ in ContainerExecResult(output: String(repeating: "y", count: 50), exitCode: 137) }
        let first = try await session.run(ChatAgentFixture.request("run_command", ["command": "yes"]))
        #expect(first.summary.contains("stopped at 0 s"))
        #expect(first.text.contains("output limit"))
        #expect(session.notice?.contains("time limit") == true)
        _ = try await session.run(ChatAgentFixture.request("run_command", ["command": "yes"]))
        await #expect(throws: ModelToolError.self) { try await session.run(ChatAgentFixture.request("run_command", ["command": "yes"])) }
        #expect(session.notice?.contains("step limit") == true)
        session.beginTurn()
        #expect(session.notice == nil)
    }

    @Test func stopDeniesTheWaitingStepAndKillsProcesses() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { try await session.run(ChatAgentFixture.request("run_command", ["command": "make"])) }
        try await reached { session.pending != nil }
        session.stop()
        await #expect(throws: ModelToolError.self) { try await task.value }
        try await reached { await !fake.execs.isEmpty }
        #expect(await fake.execs == [["sh", "-c", "kill -9 -1"]])
    }

    @Test func internetSwapsTheContainerAndEndRemovesIt() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        await session.change { $0.internet = true }
        #expect(await fake.started.map { $0.setup.internet } == [false, true])
        #expect(await fake.removed == ["c1"])
        let work = try #require(session.workspace?.work)
        await session.end()
        #expect(await fake.removed == ["c1", "c2"])
        #expect(!FileManager.default.fileExists(atPath: work.path))
        await #expect(throws: ModelToolError.self) { try await session.run(ChatAgentFixture.request("run_command", ["command": "ls"])) }
    }

    @Test func internetOpensTheNetworkAndLiftsTheBlock() {
        let online = DockerChatAgentContainer.createBody(work: URL(fileURLWithPath: "/copy/work"), setup: ChatAgentSetup(internet: true), session: "s")
        #expect((online["HostConfig"] as? [String: Any])?["NetworkMode"] as? String == "bridge")
        #expect((online["Labels"] as? [String: String])?["dev.getnoodle.egress"] == nil)
    }
}
