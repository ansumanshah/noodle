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

    /// The Chat page is not on screen here, as when the person moved to another page before the reply ended.
    @Test func aReplyThatEndsAwayFromTheChatPageStillListsItsChanges() async throws {
        let (session, parent) = try await ready(FakeChatAgentContainer())
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), agent: session)
        store.newChat()
        let chat = store.chat.appendUser("hi", modelID: "local", attachments: [], documents: [])
        await session.start(folder: parent.appendingPathComponent("source"), conversation: chat)
        #expect(!store.agentHasUnappliedWork)
        await store.runPrompt("Change a.txt", modelID: "local") { _, emit, _ in
            #expect(store.agentHasUnappliedWork)   // quitting mid-reply would lose work too
            let work = try #require(session.workspace?.work)
            try "agent".write(to: work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            emit("Done.")
        }
        #expect(session.changes.map(\.path) == ["a.txt"])
        #expect(store.agentHasUnappliedWork && !store.busy)
    }

    @Test func aCopyThatCannotBeReadCountsAsUnappliedWork() async throws {
        let (session, parent) = try await ready(FakeChatAgentContainer())
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), agent: session)
        let locked = try #require(session.workspace?.work).appendingPathComponent("locked.txt")
        try "x".write(to: locked, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        await session.endTurn()
        #expect(session.changes.isEmpty && session.changesUnknown && store.agentHasUnappliedWork)
        #expect(session.notice?.contains("Could not list") == true)
        await session.end()
        #expect(!store.agentHasUnappliedWork)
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
