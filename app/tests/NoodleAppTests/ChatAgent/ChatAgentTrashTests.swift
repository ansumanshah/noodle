import Foundation
import Testing
@testable import NoodleApp

/// A file the agent deleted, or moved where the review cannot see it, is never lost by Apply.
@Suite struct ChatAgentTrashTests {
    private let fm = FileManager.default

    @Test(arguments: ["node_modules", "target"])
    func aFileMovedIntoASkippedFolderGoesToTheTrash(folder: String) throws {
        var (ws, root) = try ChatAgentFixture.workspace()
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: ws.source) }
        try fm.createDirectory(at: ws.work.appendingPathComponent(folder), withIntermediateDirectories: true)
        try fm.moveItem(at: ws.work.appendingPathComponent("a.txt"), to: ws.work.appendingPathComponent("\(folder)/renamed.txt"))
        let changes = try ws.changes()
        #expect(changes.map(\.path) == ["a.txt"] && changes.map(\.kind) == [.deleted])
        #expect(ws.diff(changes[0]).contains("Trash"))
        let report = ws.apply(changes)
        #expect(report.applied == ["a.txt"] && report.trashed == ["a.txt"])
        #expect(!fm.fileExists(atPath: ws.source.appendingPathComponent("a.txt").path))
        #expect(try String(contentsOf: root.appendingPathComponent("trash/a.txt"), encoding: .utf8) == "one\n")
        #expect(try ws.changes().isEmpty)
    }

    @Test func aFileStaysWhereItIsWhenTheTrashRefusesIt() throws {
        var (ws, root) = try ChatAgentFixture.workspace()
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: ws.source) }
        ws.trash = { _ in throw CocoaError(.featureUnsupported) }
        try fm.removeItem(at: ws.work.appendingPathComponent("a.txt"))
        let report = ws.apply(try ws.changes())
        #expect(report.applied.isEmpty && report.trashed.isEmpty && report.skipped.map(\.path) == ["a.txt"])
        #expect(report.skipped.first?.reason.contains("Trash") == true)
        #expect(try String(contentsOf: ws.source.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
        #expect(try ws.changes().map(\.path) == ["a.txt"], "still listed, so it can be tried again")
    }

    @Test func aFileReplacedByAFolderNeverSendsTheFolderToTheTrash() throws {
        var (ws, root) = try ChatAgentFixture.workspace()
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: ws.source) }
        try fm.removeItem(at: ws.work.appendingPathComponent("a.txt"))
        try fm.createDirectory(at: ws.work.appendingPathComponent("a.txt"), withIntermediateDirectories: true)
        try "new".write(to: ws.work.appendingPathComponent("a.txt/x"), atomically: true, encoding: .utf8)
        let changes = try ws.changes()
        #expect(changes.map(\.path) == ["a.txt", "a.txt/x"] && changes.map(\.kind) == [.deleted, .added])
        // First without the new file, then with it: the order that used to remove the folder on the second Apply.
        #expect(ws.apply([changes[0]], leftOut: [changes[1]]).trashed.isEmpty)
        #expect(ws.apply(try ws.changes()).trashed.isEmpty)
        #expect(try String(contentsOf: ws.source.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
    }

    @Test func aFileThatIsBackInTheCopyIsNotRemoved() throws {
        var (ws, root) = try ChatAgentFixture.workspace()
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: ws.source) }
        try fm.removeItem(at: ws.work.appendingPathComponent("a.txt"))
        let reviewed = try ws.changes()
        try "again\n".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(ws.apply(reviewed).trashed.isEmpty)
        #expect(try String(contentsOf: ws.source.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
        #expect(try ws.changes().map(\.kind) == [.modified], "the new file is offered for review")
    }
}
