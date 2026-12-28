import Foundation
import NoodleModels

/// One Apply, kept so it can be undone and applied again: both versions of every file it touched.
struct ChatAgentApplied: Codable, Identifiable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        let path: String
        /// Names the kept copies, `before/<slot>` and `after/<slot>`.
        let slot: Int
        /// Fingerprints (`ChatAgentWorkspace.fingerprint`) before and after Apply; nil means no file was there.
        let before: String?
        let after: String?
        var undone = false

        var kind: ChatAgentChange.Kind { before == nil ? .added : after == nil ? .deleted : .modified }
    }

    let id: UUID
    /// The folder it was applied to.
    let folder: String
    let date: Date
    var files: [File]
    /// Folders Apply made for new files, outermost first. Undo removes the ones that are empty again.
    var madeFolders: [String] = []

    var undoneCount: Int { files.count(where: \.undone) }
    /// Also true after an Undo that had to leave some files alone, so what it did undo can be applied again.
    var isUndone: Bool { undoneCount > 0 }
    var folderName: String { (folder as NSString).lastPathComponent }
}

/// Where the kept versions live: `<root>/<id>/record.json`, `before/` and `after/`. The copies are APFS clones when the
/// folder is on the same disk, so they take almost no space until a file changes again.
struct ChatAgentUndoStore: Equatable, Sendable {
    enum Side: String { case before, after }

    static let days = 30
    private let base: URL
    init(root: URL) { base = root }
    var root: URL { ModelChatPersistence.current(base) }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    func file(_ id: UUID, _ side: Side, _ slot: Int) -> URL {
        folder(id).appendingPathComponent(side.rawValue, isDirectory: true).appendingPathComponent(String(slot))
    }

    private func recordFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("record.json") }

    /// Written before the first file is touched, with everything Apply is about to do, so a crash halfway can still be
    /// undone: a file it never reached is found as it was and left alone.
    func begin(_ record: ChatAgentApplied) throws {
        guard !ModelChatPersistence.paused else { throw ModelToolError(String(localized: "Noodle’s data folder is being moved")) }
        for side in [Side.before, .after] {
            try FileManager.default.createDirectory(at: folder(record.id).appendingPathComponent(side.rawValue, isDirectory: true),
                                                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try save(record)
    }

    /// Refused while the data folder moves: the copies would be left in the old one.
    func save(_ record: ChatAgentApplied) throws {
        try ModelChatPersistence.write(JSONEncoder().encode(record), to: recordFile(record.id))
    }

    func load(_ id: UUID) -> ChatAgentApplied? {
        (try? Data(contentsOf: recordFile(id))).flatMap { try? JSONDecoder().decode(ChatAgentApplied.self, from: $0) }
    }

    /// Keeps `file` as one side of a slot and proves the copy is the version that is about to be replaced.
    func keep(_ file: URL, _ id: UUID, _ side: Side, _ slot: Int, expecting content: String?) throws {
        let kept = self.file(id, side, slot)
        do { try FileManager.default.copyItem(at: file, to: kept) } catch {
            throw ModelToolError(String(localized: "Its old version could not be kept for Undo, so it was left as it is (\(error.localizedDescription))."))
        }
        // A locked file stays locked where it is; a locked copy could never be cleaned up.
        lchflags(kept.path, 0)
        guard try ChatAgentWorkspace.fingerprint(kept.path) == content else {
            throw ModelToolError(String(localized: "Changed in your folder since the copy, so it was left as it is."))
        }
    }

    /// Newest first.
    func list() -> [ChatAgentApplied] {
        ids().compactMap(load).sorted { $0.date > $1.date }
    }

    private func ids() -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap(UUID.init(uuidString:))
    }

    func remove(_ id: UUID) { try? FileManager.default.removeItem(at: folder(id)) }

    /// Drops what is older than `days`. A record that cannot be read goes by its folder's date.
    func prune(now: Date = Date()) {
        let oldest = now.addingTimeInterval(-Double(Self.days) * 86_400)
        for id in ids() {
            let made = (try? FileManager.default.attributesOfItem(atPath: folder(id).path))?[.modificationDate] as? Date
            if load(id)?.date ?? made ?? now < oldest { remove(id) }
        }
    }
}

extension ChatAgentUndoStore {
    /// Undo puts every file of an Apply back to how it was; with `undo` false it applies them again. A file is touched only
    /// while it is still exactly what the last step left, so an edit made since is never lost. What is taken away goes to the Trash.
    func restore(_ id: UUID, undo: Bool, trash: (URL) throws -> Void) -> ChatAgentApplyReport {
        var report = ChatAgentApplyReport(step: undo ? .undone : .appliedAgain, record: id)
        guard var record = load(id) else {
            report.problem = String(localized: "The old versions are no longer here, so nothing was changed.")
            return report
        }
        let folder = URL(fileURLWithPath: record.folder, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard folder.resolvingSymlinksInPath().path == record.folder,
              FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            report.problem = String(localized: "The folder is not at \(record.folder) any more, so nothing was changed.")
            return report
        }
        // Files that come back first, files that go away last.
        let pending = record.files.indices.filter { record.files[$0].undone != undo }
        let wanted = { (file: ChatAgentApplied.File) in undo ? file.before : file.after }
        for index in pending.filter({ wanted(record.files[$0]) != nil }) + pending.filter({ wanted(record.files[$0]) == nil }) {
            let file = record.files[index]
            do {
                let changed = try restore(file, of: record, in: folder, undo: undo, trash: trash)
                record.files[index].undone = undo
                report.applied.append(file.path)
                if changed, wanted(file) == nil { report.trashed.append(file.path) }
            } catch {
                report.skipped.append((file.path, error.localizedDescription))
            }
        }
        if undo { Self.removeEmpty(record.madeFolders, in: folder) }
        do { try save(record) } catch {
            report.problem = String(localized: "The files were changed, but Noodle could not note that down (\(error.localizedDescription)).")
        }
        return report
    }

    /// Returns false when the file already was as wanted.
    private func restore(_ file: ChatAgentApplied.File, of record: ChatAgentApplied, in folder: URL, undo: Bool,
                         trash: (URL) throws -> Void) throws -> Bool {
        let (expected, wanted) = undo ? (file.after, file.before) : (file.before, file.after)
        let parts = try ChatAgentWorkspace.components(file.path)
        let live = folder.appendingPathComponent(file.path).path
        func untouched() throws {
            guard try ChatAgentWorkspace.fingerprint(live) == expected else {
                throw ModelToolError(String(localized: "Changed since then, so it was left as it is."))
            }
        }
        if try ChatAgentWorkspace.fingerprint(live) == wanted { return false }
        try untouched()
        guard let wanted else {
            try ChatAgentWorkspace.discard(ChatAgentWorkspace.inside(folder, parts, creating: false), with: trash)
            return true
        }
        let kept = self.file(record.id, undo ? .before : .after, file.slot)
        guard try ChatAgentWorkspace.fingerprint(kept.path) == wanted else {
            throw ModelToolError(String(localized: "The kept version is missing or damaged, so it was left as it is."))
        }
        try ChatAgentWorkspace.place(kept, at: ChatAgentWorkspace.inside(folder, parts, creating: true), replacing: expected, beforeReplacing: untouched)
        return true
    }

    /// Removes folders, innermost first, that hold nothing. Never one outside `root`, whatever the record says.
    static func removeEmpty(_ folders: [String], in root: URL) {
        for folder in folders.reversed() {
            guard let parts = try? ChatAgentWorkspace.components(folder),
                  let place = try? ChatAgentWorkspace.inside(root, parts, creating: false) else { continue }
            rmdir(place.path)
        }
    }
}
