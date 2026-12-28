import Foundation

/// Takes an applied run out of its folder again. Apply keeps a copy of every file it touches, before and after, beside the
/// run's record (on APFS a copy takes no space until a file changes). Undo puts the old copies back. It never reverses the
/// patch: git looks for matching text anywhere in a file, so it could rewrite the person's own lines.
struct AgentUndo {
    private struct File: Codable {
        var path: String
        var staged: String?
        var stagedAfter: String?
    }
    private struct Journal: Codable {
        var files: [File]
        /// False until Apply ended and the copies of its result were made.
        var finished = false
    }
    private typealias Change = (path: String, to: URL?)

    let folder: URL
    /// `<run>/undo`
    let copies: URL
    var git = "/usr/bin/git"
    private var files: FileManager { .default }
    private func copy(_ side: String, _ number: Int) -> URL { copies.appendingPathComponent("\(side)-\(number)") }
    private var journalFile: URL { copies.appendingPathComponent("journal.json") }

    // MARK: Apply

    func apply(_ patch: Data) throws -> String {
        try withPrivateFile(patch) { file in
            let place = try AgentPatchPlace(folder: folder, git: git)
            let paths = try place.paths(file), index = try place.index()
            if files.fileExists(atPath: copies.path) { try files.removeItem(at: copies) }
            try files.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var journal = Journal(files: paths.map { File(path: $0, staged: index[$0]) })
            for (n, path) in paths.enumerated() { if let old = present(path, in: place.top) { try files.copyItem(at: old, to: copy("before", n)) } }
            try save(journal)
            let said: String
            do { said = try place.apply(file) } catch {
                // git removes old files before it writes new ones, so a failure halfway can leave one missing.
                try put(paths.enumerated().map { ($1, existing(copy("before", $0))) }, in: place.top)
                throw error
            }
            // The changes are in the folder now. Without these copies only Undo is lost.
            do {
                let after = try place.index()
                for (n, path) in paths.enumerated() {
                    journal.files[n].stagedAfter = after[path]
                    if let new = present(path, in: place.top) { try files.copyItem(at: new, to: copy("after", n)) }
                }
                journal.finished = true
                try save(journal)
            } catch {}
            return said
        }
    }

    // MARK: Undo

    /// Returns the files whose staged content could not be put back. Throws before changing anything when the person
    /// changed the same lines since.
    func undo() throws -> [String] {
        guard let data = try? Data(contentsOf: journalFile), let journal = try? JSONDecoder().decode(Journal.self, from: data) else {
            throw AgentError.workspace("there are no copies of the old files, so this cannot be undone")
        }
        let place = try AgentPatchPlace(folder: folder, git: git), top = place.top
        let merged = files.temporaryDirectory.appendingPathComponent("noodle-agent-undo-\(UUID().uuidString)")
        try files.createDirectory(at: merged, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: merged) }
        var changes: [Change] = [], edited: [String] = []
        for (n, file) in journal.files.enumerated() {
            let now = present(file.path, in: top), before = existing(copy("before", n)), after = existing(copy("after", n))
            if same(now, before) { continue }
            guard journal.finished else { throw AgentError.workspace("Apply did not finish, so this cannot be undone. The old files are in \(copies.path)") }
            if same(now, after) { changes.append((file.path, before)); continue }
            guard let now, let before, let after, [now, before, after].allSatisfy({ !isLink($0) }), mode(now) == mode(after),
                  let text = try place.merge(now: now, after: after, before: before) else { edited.append(file.path); continue }
            let result = merged.appendingPathComponent("\(n)")
            try text.write(to: result)
            try files.setAttributes([.posixPermissions: mode(before)], ofItemAtPath: result.path)
            changes.append((file.path, result))
        }
        guard edited.isEmpty else {
            throw AgentError.workspace("you changed the same places since, so nothing was undone: \(edited.map { AgentEvent.printable($0) }.joined(separator: ", "))")
        }
        try put(changes, in: top)
        return (try? restoreIndex(journal, place)) ?? journal.files.filter { $0.staged != $0.stagedAfter }.map(\.path)
    }

    /// Only entries that are still what Apply made of them. What the person staged since stays, and is reported.
    private func restoreIndex(_ journal: Journal, _ place: AgentPatchPlace) throws -> [String] {
        let index = try place.index(), touched = journal.files.filter { $0.staged != $0.stagedAfter }
        let ours = touched.filter { index[$0.path] == $0.stagedAfter && $0.staged?.contains(",") != true }
        let kept = touched.filter { index[$0.path] != $0.stagedAfter && index[$0.path] != $0.staged }.map(\.path)
        return try place.setIndex(ours.map { ($0.path, $0.staged, $0.stagedAfter) }) ? kept : kept + ours.map(\.path)
    }

    // MARK: Files

    /// All of the changes or none: what is there now is copied first and put back when one fails.
    private func put(_ changes: [Change], in top: URL) throws {
        let changes = changes.filter { !same(present($0.path, in: top), $0.to) }
        guard !changes.isEmpty else { return }
        let now = copies.appendingPathComponent("now-\(UUID().uuidString)")
        try files.createDirectory(at: now, withIntermediateDirectories: true)
        var old: [Change] = []
        for (n, change) in changes.enumerated() {
            let kept = now.appendingPathComponent("\(n)")
            if let current = present(change.path, in: top) { try files.copyItem(at: current, to: kept) }
            old.append((change.path, existing(kept)))
        }
        do { try write(changes, in: top) } catch {
            do { try write(old.filter { !same(present($0.path, in: top), $0.to) }, in: top) } catch {
                throw AgentError.workspace("some files could not be put back: \(error.localizedDescription). Copies of them are in \(now.path)")
            }
            try? files.removeItem(at: now)
            throw AgentError.workspace("nothing was changed: \(error.localizedDescription)")
        }
        try? files.removeItem(at: now)
    }

    /// Removals first: a file can stand where a folder has to go.
    private func write(_ changes: [Change], in top: URL) throws {
        let floor = AgentPatchPlace.real(folder).path + "/"
        for change in changes where change.to == nil {
            guard let file = present(change.path, in: top) else { continue }
            try files.removeItem(at: file)
            var parent = file.deletingLastPathComponent()
            while parent.path.hasPrefix(floor), rmdir(parent.path) == 0 { parent.deleteLastPathComponent() }
        }
        for case let (path, source?) in changes {
            let file = top.appendingPathComponent(path), parent = file.deletingLastPathComponent()
            try files.createDirectory(at: parent, withIntermediateDirectories: true)
            guard hasPlainParents(path, in: top) else { throw AgentError.workspace("\(AgentEvent.printable(path)) is behind a link") }
            let fresh = parent.appendingPathComponent(".noodle-undo-\(UUID().uuidString)")
            defer { try? files.removeItem(at: fresh) }
            try files.copyItem(at: source, to: fresh)
            // A new date, so build tools see the change.
            if !isLink(fresh) { try files.setAttributes([.modificationDate: Date()], ofItemAtPath: fresh.path) }
            guard rename(fresh.path, file.path) == 0 else { throw AgentError.workspace("\(AgentEvent.printable(path)): \(String(cString: strerror(errno)))") }
        }
    }

    private func save(_ journal: Journal) throws { try JSONEncoder().encode(journal).write(to: journalFile, options: .atomic) }

    private func kind(_ file: URL) -> FileAttributeType? { (try? files.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType }
    private func isLink(_ file: URL) -> Bool { kind(file) == .typeSymbolicLink }
    private func mode(_ file: URL) -> Int { ((try? files.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0o644 }
    /// A file or a link, never followed. Nil for nothing and for a folder.
    private func existing(_ file: URL) -> URL? { [.typeRegular, .typeSymbolicLink].contains(kind(file)) ? file : nil }

    private func hasPlainParents(_ path: String, in top: URL) -> Bool {
        var at = top
        return path.split(separator: "/").dropLast().allSatisfy { at.appendPathComponent(String($0)); return kind(at) == .typeDirectory }
    }

    private func present(_ path: String, in top: URL) -> URL? {
        hasPlainParents(path, in: top) ? existing(top.appendingPathComponent(path)) : nil
    }

    private func same(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        guard isLink(a) == isLink(b) else { return false }
        if isLink(a) { return (try? files.destinationOfSymbolicLink(atPath: a.path)) == (try? files.destinationOfSymbolicLink(atPath: b.path)) }
        return mode(a) == mode(b) && files.contentsEqual(atPath: a.path, andPath: b.path)
    }
}
