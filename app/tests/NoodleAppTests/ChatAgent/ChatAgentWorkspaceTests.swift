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
        #expect(changes.map(\.path) == ["a.txt", "gone.txt", "new/deep/c.txt"] && changes.map(\.kind) == [.modified, .deleted, .added])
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

    @Test func aMovedFileIsNeverDeletedWhenItsNewPlaceWasNotWritten() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        let fm = FileManager.default
        // Only the letter case changes: the new name is the old file on APFS, so the add is refused.
        try fm.moveItem(at: ws.work.appendingPathComponent("a.txt"), to: ws.work.appendingPathComponent("tmp"))
        try fm.moveItem(at: ws.work.appendingPathComponent("tmp"), to: ws.work.appendingPathComponent("A.txt"))
        #expect(ws.apply(try ws.changes()).applied.isEmpty)
        #expect(text(ws.source, "a.txt") == "one\n")
        // The person leaves out the new place but not the delete.
        try fm.moveItem(at: ws.work.appendingPathComponent("gone.txt"), to: ws.work.appendingPathComponent("kept.txt"))
        let changes = try ws.changes().filter { ["gone.txt", "kept.txt"].contains($0.path) }
        let report = ws.apply(changes.filter { $0.kind == .deleted }, leftOut: changes.filter { $0.kind == .added })
        #expect(report.applied.isEmpty && fm.fileExists(atPath: ws.source.appendingPathComponent("gone.txt").path))
        // With both, it moves.
        #expect(ws.apply(changes).applied == ["kept.txt", "gone.txt"])
    }

    @Test func aFileMovedOntoAnotherIsKeptWhenThatOneIsRefused() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        let fm = FileManager.default
        _ = try fm.replaceItemAt(ws.work.appendingPathComponent("a.txt"), withItemAt: ws.work.appendingPathComponent("gone.txt"))
        let changes = try ws.changes()
        #expect(changes.map(\.kind) == [.modified, .deleted])
        #expect(ws.apply([changes[1]], leftOut: [changes[0]]).applied.isEmpty)
        try "mine".write(to: ws.source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let report = ws.apply(changes)
        #expect(report.applied.isEmpty && report.skipped.last?.reason.contains("a.txt") == true)
        #expect(fm.fileExists(atPath: ws.source.appendingPathComponent("gone.txt").path))
    }

    @Test func reviewSaysWhenALargeFileIsReplaced() throws {
        let (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        try Data(count: 1_200_000).write(to: ws.source.appendingPathComponent("a.txt"))
        try "tiny".write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(ws.diff(try #require(try ws.changes().first)).hasPrefix("Replaces a binary or large file"))
    }

    @Test func onlyReviewedContentIsAppliedAndPermissionsStay() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        let live = ws.source.appendingPathComponent("a.txt").path, copy = ws.work.appendingPathComponent("a.txt")
        func mode() throws -> Int? { try FileManager.default.attributesOfItem(atPath: live)[.posixPermissions] as? Int }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: live)
        try "reviewed".write(to: copy, atomically: true, encoding: .utf8)
        let reviewed = try ws.changes()
        try "swapped".write(to: copy, atomically: true, encoding: .utf8)
        #expect(ws.apply(reviewed).applied.isEmpty && text(ws.source, "a.txt") == "one\n")
        #expect(ws.apply(try ws.changes()).applied == ["a.txt"])
        #expect(try mode() == 0o600 && text(ws.source, "a.txt") == "swapped")
        try "tool".write(to: copy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        let runs = try ws.changes()
        #expect(runs.first?.runsCode == true && ws.apply(runs).applied == ["a.txt"])
        #expect(try mode() == 0o700)
    }

    @Test func reviewShowsNewLinesOfARewrittenFileAndHiddenCharacters() throws {
        let (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        try (0..<300).map { "old \($0)" }.joined(separator: "\n").write(to: ws.source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try ((0..<300).map { "new \($0)" } + ["x\u{202E}y"]).joined(separator: "\n").write(to: ws.work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let diff = ws.diff(try #require(try ws.changes().first))
        #expect(diff.contains("- old 299") && diff.contains("+ new 299") && diff.contains("x<U+202E>y"))
    }

    @Test func gitFoldersAreRefusedInAnyCaseAndDepth() throws {
        var (ws, root) = try workspace()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: ws.source) }
        let paths = [".Git/hooks/pre-commit", ".GIT/config", "sub/.git/hooks/x", "sub/.Git/x"]
        let report = ws.apply(paths.map { ChatAgentChange(path: $0, kind: .added) })
        #expect(report.applied.isEmpty && report.skipped.count == paths.count)
        #expect(ChatAgentChange.runsCode(".hu\u{17F}ky/pre-commit") && ChatAgentChange.runsCode("make\u{FB01}le"))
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
