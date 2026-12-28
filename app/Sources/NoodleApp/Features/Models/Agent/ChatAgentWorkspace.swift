import CryptoKit
import Foundation
import NoodleCore
import NoodleModels

/// One file the agent changed in the copy.
struct ChatAgentChange: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case added, modified, deleted }
    let path: String
    let kind: Kind
    /// Applying it can make code run later on the Mac: a hook, task, workflow or a file that became executable.
    var runsCode = false
    /// Fingerprint of the copy's file when it was listed. Apply refuses any other content.
    var content: String?
    /// Content the review cannot show, because it is binary, larger than 1 MB or a link.
    var unseen: Unseen?
    /// `old`: the file it replaces, with its size, whatever the new one is. `new`: only the agent's version.
    enum Unseen: Equatable, Sendable { case old(bytes: Int64), new }
    var id: String { path }

    static func runsCode(_ path: String) -> Bool {
        // As APFS compares names: `.Git/hooks` is the real `.git/hooks`.
        let path = DiskName.folded(path)
        let name = (path as NSString).lastPathComponent
        let folders = [".husky/", ".githooks/", ".github/workflows/", ".git/", ".devcontainer/"]
        let files: Set<String> = [".envrc", "tasks.json", "launch.json", "package.json", "makefile", "justfile", ".bashrc", ".zshrc", ".profile"]
        return files.contains(name) || folders.contains { path.hasPrefix($0) || path.contains("/" + $0) }
    }
}

/// The copy the container works on, and the fingerprint of the folder at the moment it was copied.
/// The live folder is only read here, except by `apply`, which the person starts.
struct ChatAgentWorkspace: Sendable {
    let source: URL
    let work: URL
    /// Relative path to a SHA-256 of a regular file, or `link:<target>` for a symbolic link.
    var baseline: [String: String]

    /// Secret-looking files the copy leaves out unless the person includes them; the bar says how many.
    var secretsLeftOut: [String] = []
    /// Where Apply puts a file the agent deleted. The review cannot see into `skipped` folders, so a "deleted" file may
    /// have been moved into one and be the only copy: it goes to the Trash, never away for good. Tests replace this.
    var trash: @Sendable (URL) throws -> Void = ChatAgentWorkspace.moveToTrash
    static let moveToTrash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// Where Apply keeps both versions of each file, so it can be undone.
    var undo: ChatAgentUndoStore
    /// The Applies this copy made. After one is undone the review compares with the folder as it is then.
    var records: Set<UUID> = []
    /// Folders the review and Apply never look at; Apply never writes into them.
    static let skipped: Set<String> = [".git", "node_modules", ".venv", "venv", "__pycache__", ".build", "target", ".DS_Store"]
    static let maximumFiles = 20_000
    static let maximumBytes: Int64 = 2_000_000_000

    /// Clones `source` into `<root>/<session>/work` (APFS clone, so near free) and fingerprints it. Refuses folders
    /// that would copy Noodle's own data (`protected`) or too much, before copying anything.
    static func prepare(source: URL, root: URL, session: String, undo: ChatAgentUndoStore, protected: [URL] = [],
                        includeSecrets: Bool = false) throws -> ChatAgentWorkspace {
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        try ChatAgentFolderCheck.refuse(source, protected: protected + [root])
        let plan = try ChatAgentFolderCheck.plan(source, includeSecrets: includeSecrets)
        let work = root.appendingPathComponent(session, isDirectory: true).appendingPathComponent("work", isDirectory: true)
        let fm = FileManager.default
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        for folder in plan.folders { try fm.createDirectory(at: work.appendingPathComponent(folder), withIntermediateDirectories: true) }
        // copyItem keeps links as links and clones on APFS; skipped dependency folders are cloned whole.
        for item in plan.items { try fm.copyItem(at: source.appendingPathComponent(item), to: work.appendingPathComponent(item)) }
        var workspace = ChatAgentWorkspace(source: source, work: work, baseline: try manifest(work), undo: undo)
        workspace.secretsLeftOut = plan.secrets
        return workspace
    }

    /// Fingerprints every file under `folder` without following links. Skips `.git` and dependency folders.
    static func manifest(_ folder: URL) throws -> [String: String] {
        let root = folder.standardizedFileURL.path
        var result: [String: String] = [:]
        var pending = [""]
        let fm = FileManager.default
        while let relative = pending.popLast() {
            let directory = relative.isEmpty ? root : root + "/" + relative
            for name in try fm.contentsOfDirectory(atPath: directory) where !skipped.contains(name) {
                let path = relative.isEmpty ? name : relative + "/" + name
                switch try fm.attributesOfItem(atPath: root + "/" + path)[.type] as? FileAttributeType {
                case .typeDirectory?: pending.append(path)
                case .typeRegular?, .typeSymbolicLink?: result[path] = try fingerprint(root + "/" + path)
                default: continue
                }
                guard result.count <= maximumFiles else {
                    throw ModelToolError(String(localized: "The folder has more than \(maximumFiles) files. Pick a smaller folder."))
                }
            }
        }
        return result
    }

    /// nil when nothing is at `path`.
    static func fingerprint(_ path: String) throws -> String? {
        let fm = FileManager.default
        guard let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType else { return nil }
        if type == .typeSymbolicLink { return "link:" + (try fm.destinationOfSymbolicLink(atPath: path)) }
        guard type == .typeRegular else { return "other" }
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        return hex(SHA256.hash(data: data))
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    func changes() throws -> [ChatAgentChange] {
        let now = try Self.manifest(work)
        let paths = Set(now.keys).union(baseline.keys)
        return paths.sorted().compactMap { path in
            switch (baseline[path], now[path]) {
            case (nil, _?): ChatAgentChange(path: path, kind: .added, runsCode: runsCode(path), content: now[path], unseen: unseen(path, old: false))
            case (_?, nil): ChatAgentChange(path: path, kind: .deleted)
            case let (old?, new?) where old != new:
                ChatAgentChange(path: path, kind: .modified, runsCode: runsCode(path), content: now[path], unseen: unseen(path, old: true))
            default: nil
            }
        }
    }

    /// A flagged name, or a file in the copy that is executable when the folder's version is not.
    private func runsCode(_ path: String) -> Bool {
        func executable(_ url: URL) -> Bool {
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int).map { $0 & 0o111 != 0 } ?? false
        }
        return ChatAgentChange.runsCode(path) || (executable(work.appendingPathComponent(path)) && !executable(source.appendingPathComponent(path)))
    }

    /// What the review cannot show of a change. Said in its row, because the lines of a small new file say nothing about
    /// the picture or database it replaces.
    private func unseen(_ path: String, old: Bool) -> ChatAgentChange.Unseen? {
        let live = source.appendingPathComponent(path)
        if old, Self.text(live) == nil {
            let size = (try? FileManager.default.attributesOfItem(atPath: live.path))?[.size] as? NSNumber
            return .old(bytes: size?.int64Value ?? 0)
        }
        return Self.text(work.appendingPathComponent(path)) == nil ? .new : nil
    }

    /// The text of a regular file the review can show, at most 1 MB of UTF-8; nil for anything else.
    private static func text(_ url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path), attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= ModelToolFiles.maximumFileBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The changed lines for the review, from the live folder's file to the copy's, with invisible characters written out.
    func diff(_ change: ChatAgentChange) -> String {
        let old = Self.text(source.appendingPathComponent(change.path))
        if change.kind == .deleted { return String(localized: "No longer here in the copy: deleted, renamed, or moved into a folder the review skips, such as node_modules. Apply moves your file to the Trash.") }
        guard let new = Self.text(work.appendingPathComponent(change.path)) else {
            return String(localized: "Binary or large file, so its content is not shown here. Uncheck it if you do not trust it.")
        }
        let lines = ChatAgentPolicy.visibleLines(ModelToolFiles.diff(old: old, new: new))
        // Without this a wiped large file would read as a small new one.
        guard change.kind == .modified, old == nil else { return lines }
        return String(localized: "Replaces a binary or large file. What it held before is not shown.") + "\n" + lines
    }

    func remove() { try? FileManager.default.removeItem(at: work.deletingLastPathComponent()) }
}
