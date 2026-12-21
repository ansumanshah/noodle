import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// Review and Apply through the session: processes stop first, left-out files stay out, internet resets.
@MainActor @Suite struct ChatAgentReviewTests {
    private func ready(_ fake: FakeChatAgentContainer) async throws -> (ChatAgentSession, URL) {
        let parent = try ChatAgentFixture.folder()
        try FileManager.default.moveItem(at: try ChatAgentFixture.folder(), to: parent.appendingPathComponent("source"))
        let session = ChatAgentSession(container: fake, root: parent.appendingPathComponent("root"), protected: [])
        await session.start(folder: parent.appendingPathComponent("source"), conversation: UUID())
        #expect(session.phase == .ready)
        return (session, parent)
    }

    @Test func applyStopsProcessesFirstAndSkipsLeftOutFiles() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        let work = try #require(session.workspace?.work)
        try "agent".write(to: work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "agent".write(to: work.appendingPathComponent("src/b.txt"), atomically: true, encoding: .utf8)
        await session.endTurn()
        #expect(await fake.execs == [["kill", "-9", "-1"]])
        #expect(session.changes.map(\.path) == ["a.txt", "src/b.txt"])
        session.toggleExcluded("src/b.txt")
        await session.apply()
        #expect(await fake.execs.prefix(2) == [["kill", "-9", "-1"], ["kill", "-9", "-1"]])
        let source = parent.appendingPathComponent("source")
        #expect((try? String(contentsOf: source.appendingPathComponent("a.txt"), encoding: .utf8)) == "agent")
        #expect((try? String(contentsOf: source.appendingPathComponent("src/b.txt"), encoding: .utf8)) == "two\n")
        #expect(session.changes.map(\.path) == ["src/b.txt"])
    }

    @Test func aFailedRemoveKeepsInternetAsItWas() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await fake.failRemoves()
        await session.setInternet(true)
        #expect(!session.internet)
        #expect(session.phase == .ready)
        #expect(session.notice?.contains("Internet was not changed") == true)
        #expect(await fake.started.count == 1)
    }

    @Test func endTurnsInternetOffButDiscardKeepsIt() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await session.setInternet(true)
        await session.discard()
        #expect(session.internet)
        #expect(await fake.started.last?.internet == true)
        await session.end()
        #expect(!session.internet)
    }
}
