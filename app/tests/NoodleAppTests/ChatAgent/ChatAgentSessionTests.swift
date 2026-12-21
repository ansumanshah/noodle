import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// The session with a fake container: approvals, limits, Stop, and what the container is made with.
@MainActor @Suite struct ChatAgentSessionTests {
    private func ready(_ fake: FakeChatAgentContainer, limits: ChatAgentLimits = .init()) async throws -> (ChatAgentSession, URL) {
        // Source and copies share one throwaway parent, so one removal cleans both.
        let parent = try ChatAgentFixture.folder()
        try FileManager.default.moveItem(at: try ChatAgentFixture.folder(), to: parent.appendingPathComponent("source"))
        let session = ChatAgentSession(container: fake, limits: limits, root: parent.appendingPathComponent("root"))
        await session.start(folder: parent.appendingPathComponent("source"), conversation: UUID())
        #expect(session.phase == .ready)
        return (session, parent)
    }

    /// Runs a call and answers the approval as soon as it appears.
    private func run(_ session: ChatAgentSession, _ request: ModelToolRequest, allow: Bool?) async -> Result<String, Error> {
        let task = Task { try await session.run(request).summary }
        if let allow {
            while session.pending == nil { await Task.yield() }
            session.decide(allow)
        }
        return await task.result
    }

    @Test func defaultAsksForWritesAndDeniedStepsNeverRun() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(session.level == .writes)
        let denied = await run(session, ChatAgentFixture.request("run_command", ["command": "rm -rf src"]), allow: false)
        #expect(throws: ModelToolError.self) { try denied.get() }
        #expect(await fake.execs.isEmpty)
        // Read-only commands run without asking.
        _ = await run(session, ChatAgentFixture.request("run_command", ["command": "ls"]), allow: nil)
        #expect(await fake.execs.last == ["timeout", "-s", "KILL", "60", "sh", "-c", "ls"])
    }

    @Test func writesGoThroughTheContainerInChunks() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ready(fake)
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
        let (session, root) = try await ready(fake, limits: ChatAgentLimits(commandSeconds: 0, outputBytes: 10, steps: 2))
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
        let (session, root) = try await ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { try await session.run(ChatAgentFixture.request("run_command", ["command": "make"])) }
        while session.pending == nil { await Task.yield() }
        session.stop()
        await #expect(throws: ModelToolError.self) { try await task.value }
        while await fake.execs.isEmpty { await Task.yield() }
        #expect(await fake.execs == [["kill", "-9", "-1"]])
    }

    @Test func internetSwapsTheContainerAndEndRemovesIt() async throws {
        let fake = FakeChatAgentContainer()
        let (session, root) = try await ready(fake)
        defer { try? FileManager.default.removeItem(at: root) }
        await session.setInternet(true)
        #expect(await fake.started.map { $0.internet } == [false, true])
        #expect(await fake.removed == ["c1"])
        let work = try #require(session.workspace?.work)
        await session.end()
        #expect(await fake.removed == ["c1", "c2"])
        #expect(!FileManager.default.fileExists(atPath: work.path))
        await #expect(throws: ModelToolError.self) { try await session.run(ChatAgentFixture.request("run_command", ["command": "ls"])) }
    }

    @Test func containerIsLockedDown() throws {
        let body = DockerChatAgentContainer.createBody(work: URL(fileURLWithPath: "/copy/work"), internet: false, session: "s")
        let host = try #require(body["HostConfig"] as? [String: Any])
        #expect(host["Binds"] as? [String] == ["/copy/work:/work"])
        #expect(host["NetworkMode"] as? String == "none")
        #expect(host["ReadonlyRootfs"] as? Bool == true)
        #expect(host["CapDrop"] as? [String] == ["ALL"])
        #expect((body["Labels"] as? [String: String])?["dev.getnoodle.egress"] == "")
        #expect((body["Image"] as? String)?.contains("@sha256:") == true)
        let online = DockerChatAgentContainer.createBody(work: URL(fileURLWithPath: "/copy/work"), internet: true, session: "s")
        #expect((online["HostConfig"] as? [String: Any])?["NetworkMode"] as? String == "bridge")
        #expect((online["Labels"] as? [String: String])?["dev.getnoodle.egress"] == nil)
    }
}
