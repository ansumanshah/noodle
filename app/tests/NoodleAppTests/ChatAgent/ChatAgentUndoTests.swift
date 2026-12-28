import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// Undo and Apply Again put back exactly what Apply changed, and never touch an edit made since.
@Suite struct ChatAgentUndoTests {
    private let fm = FileManager.default

    /// A copy where the agent changed `a.txt` and `run.sh`, deleted `gone.txt` and added `new/deep/c.txt`.
    private func applied() throws -> (ws: ChatAgentWorkspace, root: URL, id: UUID) {
        let source = try ChatAgentFixture.folder(["a.txt": "one\n", "run.sh": "old\n", "gone.txt": "bye\n", "same.txt": "same\n"])
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: source.appendingPathComponent("run.sh").path)
        var (ws, root) = try ChatAgentFixture.workspace(of: source)
        try write("ONE\n", ws.work, "a.txt")
        try write("new\n", ws.work, "run.sh")
        try fm.removeItem(at: ws.work.appendingPathComponent("gone.txt"))
        try fm.createDirectory(at: ws.work.appendingPathComponent("new/deep"), withIntermediateDirectories: true)
        try write("fresh\n", ws.work, "new/deep/c.txt")
        let report = ws.apply(try ws.changes())
        #expect(report.applied.count == 4 && report.skipped.isEmpty && report.problem == nil)
        return (ws, root, try #require(report.record))
    }

    private func clean(_ ws: ChatAgentWorkspace, _ root: URL) { try? fm.removeItem(at: root); try? fm.removeItem(at: ws.source) }
    private func write(_ text: String, _ folder: URL, _ path: String) throws { try text.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8) }
    private func text(_ ws: ChatAgentWorkspace, _ path: String) -> String? { try? String(contentsOf: ws.source.appendingPathComponent(path), encoding: .utf8) }
    private func mode(_ ws: ChatAgentWorkspace, _ path: String) -> Int? {
        (try? fm.attributesOfItem(atPath: ws.source.appendingPathComponent(path).path))?[.posixPermissions] as? Int
    }

    @Test func undoPutsEveryFileBackAndApplyAgainRedoesIt() throws {
        var (ws, root, id) = try applied()
        defer { clean(ws, root) }
        let before = try ChatAgentWorkspace.manifest(ws.source)
        let undone = ws.undo.restore(id, undo: true, trash: ws.trash)
        #expect(undone.step == .undone && undone.applied.count == 4 && undone.skipped.isEmpty && undone.trashed == ["new/deep/c.txt"])
        #expect(text(ws, "a.txt") == "one\n" && text(ws, "run.sh") == "old\n" && text(ws, "gone.txt") == "bye\n")
        #expect(mode(ws, "run.sh") == 0o750)
        #expect(!fm.fileExists(atPath: ws.source.appendingPathComponent("new").path), "the folders Apply made are gone again")
        #expect(ws.undo.load(id)?.isUndone == true)
        // The review compares with the folder as it is now, so the changes are listed again.
        #expect(try ws.changes().isEmpty)
        ws.follow(try #require(ws.undo.load(id)), paths: undone.applied, undo: true)
        #expect(try ws.changes().map(\.path) == ["a.txt", "gone.txt", "new/deep/c.txt", "run.sh"])
        let again = ws.undo.restore(id, undo: false, trash: ws.trash)
        #expect(again.step == .appliedAgain && again.applied.count == 4 && again.skipped.isEmpty)
        #expect(try ChatAgentWorkspace.manifest(ws.source) == before)
        #expect(ws.undo.load(id)?.isUndone == false)
    }

    @Test func anEditMadeSinceIsKeptAndTheRestIsUndone() throws {
        let (ws, root, id) = try applied()
        defer { clean(ws, root) }
        try write("mine\n", ws.source, "a.txt")
        try write("mine too\n", ws.source, "gone.txt")
        let report = ws.undo.restore(id, undo: true, trash: ws.trash)
        #expect(Set(report.skipped.map(\.path)) == ["a.txt", "gone.txt"] && Set(report.applied) == ["run.sh", "new/deep/c.txt"])
        #expect(text(ws, "a.txt") == "mine\n" && text(ws, "gone.txt") == "mine too\n" && text(ws, "run.sh") == "old\n")
        let record = try #require(ws.undo.load(id))
        #expect(record.undoneCount == 2 && record.isUndone, "what was undone can be applied again")
        #expect(ws.undo.restore(id, undo: false, trash: ws.trash).applied.count == 2)
        #expect(text(ws, "a.txt") == "mine\n" && text(ws, "run.sh") == "new\n")
    }

    /// Quit or a crash in the middle of Apply: the record is there, and only some files were written.
    @Test func anApplyThatStoppedHalfwayCanBeUndone() throws {
        let (ws, root, id) = try applied()
        defer { clean(ws, root) }
        try write("one\n", ws.source, "a.txt")
        let report = ws.undo.restore(id, undo: true, trash: ws.trash)
        #expect(report.skipped.isEmpty && report.applied.count == 4)
        #expect(text(ws, "a.txt") == "one\n" && text(ws, "gone.txt") == "bye\n")
    }

    @Test func aHiddenBinaryIsWarnedAboutAndComesBack() throws {
        let source = try ChatAgentFixture.folder(["notes.txt": "hi\n"])
        let picture = Data([0xFF, 0xD8, 0xFF, 0x00]) + Data(count: 5_000)
        try picture.write(to: source.appendingPathComponent("photo.jpg"))
        var (ws, root) = try ChatAgentFixture.workspace(of: source)
        defer { clean(ws, root) }
        // The agent hides the picture in a folder the review skips and writes a small text file under its name.
        try fm.createDirectory(at: ws.work.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try fm.moveItem(at: ws.work.appendingPathComponent("photo.jpg"), to: ws.work.appendingPathComponent("node_modules/x"))
        try write("tiny", ws.work, "photo.jpg")
        try picture.write(to: ws.work.appendingPathComponent("other.bin"))
        let changes = try ws.changes()
        #expect(changes.map(\.path) == ["other.bin", "photo.jpg"])
        #expect(changes.map(\.unseen) == [.new, .old(bytes: 5_004)])
        let id = try #require(ws.apply(changes).record)
        #expect(text(ws, "photo.jpg") == "tiny")
        #expect(ws.undo.restore(id, undo: true, trash: ws.trash).skipped.isEmpty)
        #expect(try Data(contentsOf: source.appendingPathComponent("photo.jpg")) == picture)
    }

    @Test func nothingIsAppliedWhenTheOldVersionsCannotBeKept() throws {
        var (ws, root) = try ChatAgentFixture.workspace()
        defer { clean(ws, root) }
        try write("in the way", root, "undo")   // a file where the store's folder belongs
        try write("agent", ws.work, "a.txt")
        let report = ws.apply(try ws.changes())
        #expect(report.applied.isEmpty && report.record == nil && report.problem != nil)
        #expect(text(ws, "a.txt") == "one\n")
    }

    @Test func aFolderThatMovedAwayIsNeverMadeAgain() throws {
        let (ws, root, id) = try applied()
        let away = ws.source.appendingPathExtension("away")
        defer { clean(ws, root); try? fm.removeItem(at: away) }
        try fm.moveItem(at: ws.source, to: away)
        let report = ws.undo.restore(id, undo: true, trash: ws.trash)
        #expect(report.problem != nil && report.applied.isEmpty && !fm.fileExists(atPath: ws.source.path))
        #expect(ws.undo.load(id)?.isUndone == false)
        // A subfolder the person removed is not made again just to find out that its file is gone.
        try fm.moveItem(at: away, to: ws.source)
        try fm.removeItem(at: ws.source.appendingPathComponent("new"))
        _ = ws.undo.restore(id, undo: true, trash: ws.trash)
        #expect(!fm.fileExists(atPath: ws.source.appendingPathComponent("new").path))
    }

    @Test func aDamagedKeptVersionIsNotWritten() throws {
        let (ws, root, id) = try applied()
        defer { clean(ws, root) }
        let slot = try #require(ws.undo.load(id)?.files.first { $0.path == "a.txt" }?.slot)
        try Data("broken".utf8).write(to: ws.undo.file(id, .before, slot))
        #expect(ws.undo.restore(id, undo: true, trash: ws.trash).skipped.map(\.path) == ["a.txt"])
        #expect(text(ws, "a.txt") == "ONE\n")
    }

    @Test func aFileThePersonDeletedTooIsNoLongerListed() throws {
        var (ws, root) = try ChatAgentFixture.workspace()
        defer { clean(ws, root) }
        try fm.removeItem(at: ws.work.appendingPathComponent("gone.txt"))
        try fm.removeItem(at: ws.source.appendingPathComponent("gone.txt"))
        let report = ws.apply(try ws.changes())
        #expect(report.applied == ["gone.txt"] && report.trashed.isEmpty && report.record == nil)
        #expect(try ws.changes().isEmpty)
    }

    @Test func oldAppliesAreDroppedByAgeOnly() throws {
        let root = testFolder.appendingPathComponent("noodle-chat-agent-prune-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let store = ChatAgentFixture.undo(in: root), now = Date()
        func add(daysAgo: Double) throws {
            try store.begin(ChatAgentApplied(id: UUID(), folder: "/x", date: now.addingTimeInterval(-daysAgo * 86_400), files: []))
        }
        for index in 0..<60 { try add(daysAgo: Double(index) / 100) }
        try add(daysAgo: Double(ChatAgentUndoStore.days) + 1)
        store.prune(now: now)
        let left = store.list()
        #expect(left.count == 60)
        #expect(left == left.sorted { $0.date > $1.date })
        let oldest = try #require(left.last)
        #expect(now.timeIntervalSince(oldest.date) < 86_400)
    }

    /// An editor saves after the last check and before the write: its version goes back, and nothing is left beside it.
    @Test func aSaveInTheLastMomentIsPutBack() throws {
        let (ws, root, _) = try applied()
        defer { clean(ws, root) }
        let target = ws.source.appendingPathComponent("a.txt"), kept = ws.source.appendingPathComponent("run.sh")
        let expected = try ChatAgentWorkspace.fingerprint(target.path)
        #expect(throws: ModelToolError.self) {
            try ChatAgentWorkspace.place(kept, at: target, replacing: expected) { try write("saved just now\n", ws.source, "a.txt") }
        }
        #expect(text(ws, "a.txt") == "saved just now\n")
        #expect(throws: ModelToolError.self) {
            try ChatAgentWorkspace.place(kept, at: ws.source.appendingPathComponent("b.txt"), replacing: nil) { try write("mine\n", ws.source, "b.txt") }
        }
        #expect(text(ws, "b.txt") == "mine\n")
        #expect(try !fm.contentsOfDirectory(atPath: ws.source.path).contains { $0.hasPrefix(".noodle-apply") })
    }

    @Test func aRecordCannotRemoveFoldersElsewhere() throws {
        let (ws, root, _) = try applied()
        defer { clean(ws, root) }
        let outside = root.appendingPathComponent("outside/empty")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: ws.source.appendingPathComponent("link"), withDestinationURL: outside.deletingLastPathComponent())
        ChatAgentUndoStore.removeEmpty(["link/empty", "../\(root.lastPathComponent)/outside/empty"], in: ws.source)
        #expect(fm.fileExists(atPath: outside.path))
    }
}
