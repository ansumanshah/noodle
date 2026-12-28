import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// Review and Apply through the session: processes stop first, left-out files stay out, internet resets.
@MainActor @Suite struct ChatAgentReviewTests {
    @Test func applyStopsProcessesFirstAndSkipsLeftOutFiles() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        let work = try #require(session.workspace?.work)
        try "agent".write(to: work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "agent".write(to: work.appendingPathComponent("src/b.txt"), atomically: true, encoding: .utf8)
        await session.endTurn()
        #expect(await fake.execs == [["sh", "-c", "kill -9 -1"]])
        #expect(session.changes.map(\.path) == ["a.txt", "src/b.txt"])
        session.toggleExcluded("src/b.txt")
        await session.apply()
        #expect(await fake.execs.prefix(2) == [["sh", "-c", "kill -9 -1"], ["sh", "-c", "kill -9 -1"]])
        let source = parent.appendingPathComponent("source")
        #expect((try? String(contentsOf: source.appendingPathComponent("a.txt"), encoding: .utf8)) == "agent")
        #expect((try? String(contentsOf: source.appendingPathComponent("src/b.txt"), encoding: .utf8)) == "two\n")
        #expect(session.changes.map(\.path) == ["src/b.txt"])
    }

    /// The Chat page is not on screen here, as when the person moved to another page before the reply ended.
    @Test func aReplyThatEndsAwayFromTheChatPageStillListsItsChanges() async throws {
        let (session, parent) = try await ChatAgentFixture.ready(FakeChatAgentContainer())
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
        let (session, parent) = try await ChatAgentFixture.ready(FakeChatAgentContainer())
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
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await fake.failRemoves()
        await session.change { $0.internet = true }
        #expect(!session.setup.internet)
        #expect(session.phase == .ready)
        #expect(session.notice?.contains("was not changed") == true)
        #expect(await fake.started.count == 1)
    }

    @Test func endTurnsInternetOffButDiscardKeepsIt() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await session.change { $0.internet = true }
        await session.discard()
        #expect(session.setup.internet)
        #expect(await fake.started.last?.setup.internet == true)
        await session.end()
        #expect(!session.setup.internet)
    }

    @Test func undoWorksFromTheSessionAndWithAgentOff() async throws {
        let (session, parent) = try await ChatAgentFixture.ready(FakeChatAgentContainer())
        defer { try? FileManager.default.removeItem(at: parent) }
        let live = parent.appendingPathComponent("source/a.txt")
        func text() -> String? { try? String(contentsOf: live, encoding: .utf8) }
        try "agent".write(to: try #require(session.workspace?.work).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        await session.endTurn()
        await session.apply()
        let id = try #require(session.report?.record)
        #expect(text() == "agent" && session.changes.isEmpty && session.applied.map(\.id) == [id])
        await session.restore(id, undo: true)
        #expect(text() == "one\n" && session.report?.step == .undone)
        #expect(session.changes.map(\.path) == ["a.txt"], "undone changes are listed again")
        await session.end()
        await session.restore(id, undo: false)
        #expect(text() == "agent" && session.applied.first?.isUndone == false)
    }

    /// Turning Agent off during Apply waits for it, and the removed copy never comes back.
    @Test func turningAgentOffDuringApplyLetsItFinish() async throws {
        let (session, parent) = try await ChatAgentFixture.ready(FakeChatAgentContainer())
        defer { try? FileManager.default.removeItem(at: parent) }
        let work = try #require(session.workspace?.work)
        for index in 0..<200 { try "agent".write(to: work.appendingPathComponent("n\(index).txt"), atomically: true, encoding: .utf8) }
        await session.endTurn()
        async let applying: Void = session.apply()
        try await reached { session.changingFolder }
        await session.end()
        await applying
        #expect(session.workspace == nil && session.phase == .off && session.changes.isEmpty)
        #expect(session.applied.first?.files.count == 200)
        #expect(FileManager.default.fileExists(atPath: parent.appendingPathComponent("source/n199.txt").path))
    }
}
