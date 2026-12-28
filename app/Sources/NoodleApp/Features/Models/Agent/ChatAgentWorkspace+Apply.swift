import CryptoKit
import Foundation
import NoodleModels

/// What Apply, Undo or Apply Again did, file by file.
struct ChatAgentApplyReport: Equatable, Sendable {
    enum Step: Equatable, Sendable { case applied, undone, appliedAgain }
    var step = Step.applied
    /// The kept Apply this belongs to, for Undo; nil when no file changed.
    var record: UUID?
    var applied: [String] = []
    /// Those of `applied` that are now in the Trash.
    var trashed: [String] = []
    /// Path and the plain reason it was left alone.
    var skipped: [(path: String, reason: String)] = []
    /// Why nothing was done at all, or what else went wrong.
    var problem: String?

    static func == (a: Self, b: Self) -> Bool {
        a.step == b.step && a.record == b.record && a.applied == b.applied && a.trashed == b.trashed && a.problem == b.problem
            && a.skipped.map(\.path) == b.skipped.map(\.path) && a.skipped.map(\.reason) == b.skipped.map(\.reason)
    }
}

extension ChatAgentWorkspace {
    /// Copies `changes` from the copy back to the live folder. Never commits, never touches a path outside the list,
    /// never follows a link out of the folder, and skips files the person changed after the copy was made.
    /// Both versions of every file are kept first (`undo`), so the whole Apply can be taken back; a file whose old version
    /// cannot be kept is left alone. Applied paths join the baseline, so the next review shows only newer changes.
    /// A move is listed as a deleted file plus an added one, or a changed one when it landed on an existing name.
    /// Deletes run last, and only when no other file was refused, or `leftOut` by the person under the same name or
    /// content: the deleted file could be the only copy in the folder. A deleted file goes to the Trash.
    mutating func apply(_ changes: [ChatAgentChange], leftOut: [ChatAgentChange] = []) -> ChatAgentApplyReport {
        var report = ChatAgentApplyReport()
        // Deleted in the copy and by the person too: both sides agree already.
        let gone = changes.filter { $0.kind == .deleted && (try? Self.fingerprint(source.appendingPathComponent($0.path).path)) == .some(nil) }
        for change in gone { baseline[change.path] = nil }
        report.applied = gone.map(\.path)
        let left = changes.filter { !gone.contains($0) }
        guard !left.isEmpty else { return report }
        let ordered = left.filter { $0.kind != .deleted } + left.filter { $0.kind == .deleted }
        var record = ChatAgentApplied(id: UUID(), folder: source.path, date: Date(), files: ordered.enumerated().map { slot, change in
            .init(path: change.path, slot: slot, before: baseline[change.path], after: change.kind == .deleted ? nil : change.content)
        })
        do { try undo.begin(record) } catch {
            undo.remove(record.id)
            report.problem = String(localized: "Nothing was applied, because the old versions could not be kept for Undo (\(error.localizedDescription)).")
            return report
        }
        var refused: String?
        for (slot, change) in ordered.enumerated() {
            do {
                if change.kind == .deleted, let blocker = refused ?? leftOut.first(where: { mayBeMoved(change, to: $0) })?.path {
                    throw ModelToolError(String(localized: "Kept, because it may have moved to \(blocker), which was not applied."))
                }
                record.madeFolders += try apply(change, record: record.id, slot: slot)
                // What Apply just checked and wrote, never a second look at the copy, which could have changed since.
                baseline[change.path] = change.kind == .deleted ? nil : change.content
                report.applied.append(change.path)
                if change.kind == .deleted { report.trashed.append(change.path) }
            } catch {
                if change.kind != .deleted, refused == nil { refused = change.path }
                report.skipped.append((change.path, error.localizedDescription))
            }
        }
        let applied = Set(report.applied)
        record.files.removeAll { !applied.contains($0.path) }
        if record.files.isEmpty { undo.remove(record.id) } else {
            // If this fails the first record stands: it also names the files that were skipped, which Undo finds unchanged.
            try? undo.save(record)
            report.record = record.id
            records.insert(record.id)
        }
        return report
    }

    /// After an Undo or Apply Again of this copy's own Apply, `paths` hold other versions in the folder. The review
    /// compares with those, so undone changes are listed again.
    mutating func follow(_ record: ChatAgentApplied, paths: [String], undo: Bool) {
        guard records.contains(record.id) else { return }
        let paths = Set(paths)
        for file in record.files where paths.contains(file.path) { baseline[file.path] = undo ? file.before : file.after }
    }

    private func mayBeMoved(_ deleted: ChatAgentChange, to other: ChatAgentChange) -> Bool {
        func name(_ path: String) -> String { (path as NSString).lastPathComponent.lowercased() }
        return other.kind != .deleted && (other.content == baseline[deleted.path] || name(other.path) == name(deleted.path))
    }

    /// Returns the folders it had to make.
    private func apply(_ change: ChatAgentChange, record: UUID, slot: Int) throws -> [String] {
        let parts = try Self.components(change.path)
        let made = change.kind == .deleted ? [] : parts.indices.dropFirst().map { parts[..<$0].joined(separator: "/") }
            .filter { !FileManager.default.fileExists(atPath: source.appendingPathComponent($0).path) }
        do {
            let target = try Self.inside(source, parts, creating: change.kind != .deleted)
            func unchanged() throws {
                guard try Self.fingerprint(target.path) == baseline[change.path] else {
                    if change.kind == .added, let old = baseline.keys.first(where: { $0.lowercased() == change.path.lowercased() }) {
                        throw ModelToolError(String(localized: "Only differs from \(old) in upper and lower case, so it was left as it is. Rename it yourself if you want it."))
                    }
                    throw ModelToolError(String(localized: "Changed in your folder since the copy, so it was left as it is."))
                }
            }
            try unchanged()
            if change.kind == .deleted {
                // Something has the name again, a new file or a folder: the review never showed that, so nothing is removed.
                guard try Self.fingerprint(work.appendingPathComponent(change.path).path) == nil else {
                    throw ModelToolError(String(localized: "Kept, because the copy has a file or folder with this name again."))
                }
            }
            if let old = baseline[change.path] { try undo.keep(target, record, .before, slot, expecting: old) }
            if change.kind == .deleted {
                try Self.discard(target, with: trash)
            } else {
                let kept = undo.file(record, .after, slot)
                try Self.copyRegularFile(Self.inside(work, parts, creating: false), to: kept, replacing: target, change: change)
                try Self.place(kept, at: target, replacing: baseline[change.path], beforeReplacing: unchanged)
            }
            return made
        } catch {
            ChatAgentUndoStore.removeEmpty(made, in: source)
            throw error
        }
    }

    static let maximumApplyBytes: Int64 = 100_000_000

    /// Copies one regular file out of the agent's copy without following a link at the last step: the open itself refuses a
    /// link (`O_NOFOLLOW`) and `fstat` checks the file that was opened, so a swap after the check cannot point it at a Mac
    /// file. Streams in 1 MB pieces to `kept`, and fails unless the bytes are the ones the review listed. `kept` gets the
    /// permissions the file will have where it replaces `target`.
    static func copyRegularFile(_ copy: URL, to kept: URL, replacing target: URL, change: ChatAgentChange) throws {
        let source = open(copy.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else {
            throw ModelToolError(String(localized: "Links and special files are not applied. Copy it yourself if you want it."))
        }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0, info.st_mode & 0o170000 == 0o100000 else {
            throw ModelToolError(String(localized: "Links and special files are not applied. Copy it yourself if you want it."))
        }
        guard Int64(info.st_size) <= maximumApplyBytes else {
            throw ModelToolError(String(localized: "Larger than 100 MB, the limit for Apply. Copy it yourself if you want it."))
        }
        let output = open(kept.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw ModelToolError(String(localized: "Could not keep a copy for Undo, so it was not applied.")) }
        defer { close(output) }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            guard count >= 0 else { throw ModelToolError(String(localized: "Could not read the agent’s copy.")) }
            if count == 0 { break }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
            let written = buffer.withUnsafeBytes { write(output, $0.baseAddress, count) }
            guard written == count else { throw ModelToolError(String(localized: "Could not keep a copy for Undo, so it was not applied.")) }
        }
        guard hex(hash.finalize()) == change.content else {
            throw ModelToolError(String(localized: "Changed in the copy after you reviewed it, so it was not applied. Look at it again."))
        }
        guard fchmod(output, mode(of: target, copy: info.st_mode, mayRun: change.runsCode)) == 0 else {
            throw ModelToolError(String(localized: "Could not keep a copy for Undo, so it was not applied."))
        }
    }
}
