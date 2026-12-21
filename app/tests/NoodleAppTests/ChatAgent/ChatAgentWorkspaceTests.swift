import Foundation
import Testing
@testable import NoodleApp

/// The copy, the review and Apply: changed, added and deleted files, conflicts, links and paths that try to escape.
@Suite struct ChatAgentWorkspaceTests {
    private func workspace() throws -> (ChatAgentWorkspace, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-chat-agent-ws-\(UUID().uuidString)")
        return (try ChatAgentWorkspace.prepare(source: try ChatAgentFixture.folder(), root: root, session: "s"), root)
    }

    private func text(_ url: URL, _ path: String) -> String? { try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }

    @Test func reviewListsAddedChangedAndDeletedThenApplyCopiesBack() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        #expect(try ws.changes().isEmpty)
        try "ONE\n".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: ws.work.appendingPathComponent("new/deep"), withIntermediateDirectories: true)
        try "fresh".write(to: ws.work.appendingPathComponent("new/deep/c.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: ws.work.appendingPathComponent("gone.txt"))
        let changes = try ws.changes()
        #expect(changes == [.init(path: "a.txt", kind: .modified), .init(path: "gone.txt", kind: .deleted),
                            .init(path: "new/deep/c.txt", kind: .added)])
        #expect(ws.diff(changes[0]).contains("ONE"))
        // The live folder is untouched until Apply.
        #expect(text(ws.source, "a.txt") == "one\n")
        let report = ws.apply(changes)
        #expect(report.applied.count == 3 && report.skipped.isEmpty)
        #expect(text(ws.source, "a.txt") == "ONE\n")
        #expect(text(ws.source, "new/deep/c.txt") == "fresh")
        #expect(!FileManager.default.fileExists(atPath: ws.source.appendingPathComponent("gone.txt").path))
        #expect(text(ws.source, "src/b.txt") == "two\n")
        #expect(try ws.changes().isEmpty)
    }

    @Test func applySkipsFilesChangedInTheFolderSinceTheCopy() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        try "agent".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "mine".write(to: ws.source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let report = ws.apply(try ws.changes())
        #expect(report.applied.isEmpty && report.skipped.map(\.path) == ["a.txt"])
        #expect(text(ws.source, "a.txt") == "mine")
    }

    @Test func gitFoldersAreRefusedInAnyCaseAndDepth() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        let paths = [".Git/hooks/pre-commit", ".GIT/config", "sub/.git/hooks/x", "sub/.Git/x"]
        let report = ws.apply(paths.map { ChatAgentChange(path: $0, kind: .added) })
        #expect(report.applied.isEmpty && report.skipped.count == paths.count)
        #expect(ChatAgentChange.runsCode(".Git/hooks/pre-commit") && ChatAgentChange.runsCode(".GitHub/Workflows/ci.yml") && ChatAgentChange.runsCode("MAKEFILE"))
    }

    @Test func escapingPathsAndLinksAreRefused() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        // A link the agent made in the copy is listed but never applied, and never followed.
        try FileManager.default.createSymbolicLink(at: ws.work.appendingPathComponent("escape"), withDestinationURL: outside)
        let report = ws.apply(try ws.changes())
        #expect(report.skipped.map(\.path) == ["escape"])
        #expect(!FileManager.default.fileExists(atPath: ws.source.appendingPathComponent("escape").path))
        // Hand-made changes that climb out, or write through a linked folder, are refused.
        try FileManager.default.createSymbolicLink(at: ws.source.appendingPathComponent("linked"), withDestinationURL: outside)
        let hostile = [ChatAgentChange(path: "../outside.txt", kind: .added), ChatAgentChange(path: "/tmp/x", kind: .added),
                       ChatAgentChange(path: "linked/x.txt", kind: .added), ChatAgentChange(path: ".git/hooks/pre-commit", kind: .added)]
        let refused = ws.apply(hostile)
        #expect(refused.applied.isEmpty && refused.skipped.count == 4)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func manifestSkipsGitAndDependencies() throws {
        let folder = try ChatAgentFixture.folder([".git/config": "x", "node_modules/m/index.js": "y", "keep.txt": "z"])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(Array(try ChatAgentWorkspace.manifest(folder).keys) == ["keep.txt"])
    }
}
