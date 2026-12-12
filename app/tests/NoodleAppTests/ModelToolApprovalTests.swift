import Foundation
import Testing
import NoodleModels
@testable import NoodleApp

/// Writes ask first; the answer decides whether the file changes, whether the folder stops asking, and undo restores.
@MainActor @Suite struct ModelToolApprovalTests {
    private static func folder() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-approval-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try "old".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)
        return path
    }

    private static func write(_ name: String, _ content: String) -> ModelToolRequest {
        let arguments = String(decoding: (try? JSONSerialization.data(withJSONObject: ["path": name, "content": content])) ?? Data(), as: UTF8.self)
        return ModelToolRequest(id: "call", name: "write_file", arguments: arguments)
    }

    /// Runs a write and answers the approval as soon as it appears.
    private static func run(_ session: ModelToolSession, _ request: ModelToolRequest, context: ModelToolSession.Context,
                            answer: ModelToolApproval.Decision?) async -> String {
        let task = Task { await session.run(request, context: context) }
        if let answer {
            while session.pendingApproval == nil { await Task.yield() }
            session.decide(answer)
        }
        return await task.value
    }

    private static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    @Test func persistedUndoWorksInAFreshSessionAndDeletingTheChatRemovesIt() async throws {
        let folder = try Self.folder()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-undo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(atPath: folder) }
        let session = ModelToolSession()
        session.undoFolder = ModelToolSession.undoFolder(home: home)
        let context = ModelToolSession.Context(folders: [folder], alwaysWrite: [folder])
        _ = await session.run(Self.write("a.txt", "new"), context: context)
        let call = try #require(session.live.first)
        let entry = try #require(session.undoFolder).appendingPathComponent(call.id + ".json")
        let mode = try FileManager.default.attributesOfItem(atPath: entry.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let fresh = ModelToolSession()
        fresh.undoFolder = session.undoFolder
        #expect(fresh.undoable == [call.id])
        #expect(fresh.undoWrite(call)?.state == .undone)
        #expect(Self.text(folder + "/a.txt") == "old" && !FileManager.default.fileExists(atPath: entry.path))

        _ = await session.run(Self.write("a.txt", "newer"), context: context)
        let second = try #require(session.live.last)
        let history = ModelChatHistory(home: home)
        let id = history.appendUser("write it", modelID: nil)
        history.appendAssistant("done", state: .completed, conversationID: id, tools: [second])
        history.delete(id)
        let secondEntry = try #require(session.undoFolder).appendingPathComponent(second.id + ".json")
        #expect(ModelToolSession().undoable.isEmpty && !FileManager.default.fileExists(atPath: secondEntry.path))
    }

    @Test func allowOnceWritesAndUndoRestores() async throws {
        let folder = try Self.folder(), session = ModelToolSession()
        let context = ModelToolSession.Context(folders: [folder])
        let task = Task { await session.run(Self.write("a.txt", "new"), context: context) }
        while session.pendingApproval == nil { await Task.yield() }
        let approval = try #require(session.pendingApproval)
        #expect(!approval.creates && approval.diff == "- old\n+ new" && Self.text(folder + "/a.txt") == "old")
        session.decide(.once)
        _ = await task.value
        #expect(Self.text(folder + "/a.txt") == "new")
        let call = try #require(session.live.last)
        #expect(call.state == .done && session.undoable.contains(call.id))
        #expect(session.undoWrite(call)?.state == .undone)
        #expect(Self.text(folder + "/a.txt") == "old" && session.undoable.isEmpty)
    }

    @Test func undoFileNameCannotLeaveItsFolder() {
        let folder = URL(fileURLWithPath: "/tmp/undo", isDirectory: true)
        for id in ["../../etc/passwd", "a/b", "..", "call_1"] {
            let file = ModelToolSession.undoFile(id, in: folder)
            #expect(file.deletingLastPathComponent().path == folder.path && !file.lastPathComponent.dropLast(5).contains("."))
        }
    }

    @Test func replaceKeepsTheFileMode() throws {
        let path = try Self.folder() + "/a.txt", files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        try ModelToolFiles.replace(path, with: Data("new".utf8))
        let mode = try files.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(Self.text(path) == "new" && mode == 0o755)
    }

    @Test func denyLeavesTheFileAlone() async throws {
        let folder = try Self.folder(), session = ModelToolSession()
        let result = await Self.run(session, Self.write("a.txt", "new"), context: .init(folders: [folder]), answer: .deny)
        #expect(result == "The user did not allow this write.")
        #expect(Self.text(folder + "/a.txt") == "old" && session.live.last?.state == .denied)
    }

    @Test func alwaysRemembersTheFolderAndUndoDeletesANewFile() async throws {
        let folder = try Self.folder(), session = ModelToolSession()
        var remembered: [String] = []
        let context = ModelToolSession.Context(folders: [folder], allowAlways: { remembered.append($0) })
        _ = await Self.run(session, Self.write("b.txt", "first"), context: context, answer: .always)
        #expect(remembered == [folder] && Self.text(folder + "/b.txt") == "first")
        // The next write in that folder does not ask.
        _ = await Self.run(session, Self.write("c.txt", "second"), context: .init(folders: [folder], alwaysWrite: remembered), answer: nil)
        #expect(Self.text(folder + "/c.txt") == "second" && session.pendingApproval == nil)
        _ = session.undoWrite(try #require(session.live.last))
        #expect(!FileManager.default.fileExists(atPath: folder + "/c.txt"))
    }

    @Test func stoppingTheReplyDenies() async throws {
        let folder = try Self.folder(), session = ModelToolSession()
        let task = Task { await session.run(Self.write("a.txt", "new"), context: .init(folders: [folder])) }
        while session.pendingApproval == nil { await Task.yield() }
        task.cancel()
        #expect(await task.value == "The user did not allow this write.")
        #expect(Self.text(folder + "/a.txt") == "old" && session.pendingApproval == nil)
    }

    @Test func writesOutsideTheFoldersFailWithoutAsking() async throws {
        let folder = try Self.folder(), session = ModelToolSession()
        let result = await Self.run(session, Self.write("../x.txt", "no"), context: .init(folders: [folder]), answer: nil)
        #expect(result.hasPrefix("Error:") && session.live.last?.state == .failed)
    }
}
