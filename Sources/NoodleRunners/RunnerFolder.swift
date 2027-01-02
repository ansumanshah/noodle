import Foundation
import NoodleCore

public enum RunnerFolderError: Error, LocalizedError, Equatable {
    case notOurs(String), insideData(String)
    public var errorDescription: String? {
        switch self {
        case .notOurs(let path): "\(path) already exists and this Noodle did not make it. Choose another folder, or rename that one."
        case .insideData(let path): "\(path) is inside Noodle's data folder. Choose a folder outside it."
        }
    }
}

/// Where jobs keep their big files: the macOS job folders, GitHub's runner and the Linux caches. The repo list, state and
/// logs always stay in Noodle's own folder, so Runners still explains itself while an external drive is unplugged.
extension RunnerStore {
    /// Noodle makes this folder inside the one you choose and deletes only in here, so your own files are never in reach.
    public static let folderName = "noodle-runners"
    private static let ownerName = ".noodle-owner"
    private var folderFile: URL { directory.appendingPathComponent("folder-path") }
    private var ownerFile: URL { directory.appendingPathComponent("folder-owner") }

    /// The chosen runner folder, or nil for the default: inside Noodle's data folder.
    public func folder() -> String? { savedPath(folderFile) }

    /// The folder that holds `work` and the runner downloads.
    public var macDirectory: URL { folder().map { URL(fileURLWithPath: $0, isDirectory: true) } ?? directory }

    public static func folder(in chosen: String) -> String {
        (chosen as NSString).lastPathComponent == folderName ? chosen : (chosen as NSString).appendingPathComponent(folderName)
    }

    /// Makes `path` (nil: the default) the runner folder and copies the runner downloads there. Call it only while
    /// Runners is off and no job folder is left. Nothing is saved when a step fails.
    public func setFolder(_ path: String?) throws {
        let fm = FileManager.default
        try ensure()
        let target = path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? directory
        if let path {
            if Self.contains(directory.deletingLastPathComponent(), target.deletingLastPathComponent()) { throw RunnerFolderError.insideData(path) }
            try claim(target)
            try fm.createDirectory(at: target.appendingPathComponent("caches"), withIntermediateDirectories: true)
        }
        // By identity, not by name: on most Mac disks `Vault` and `vault` are one folder.
        if folderReady, !Self.same(target, macDirectory) {
            for install in installDirectories {
                let moved = target.appendingPathComponent(install.lastPathComponent)
                if !fm.fileExists(atPath: moved.path) {
                    // Copied aside and renamed, so a cut-off copy never passes for a whole runner. `sweep` clears the rest.
                    let partial = target.appendingPathComponent(".download-\(getpid())", isDirectory: true)
                    try? fm.removeItem(at: partial)
                    try fm.copyItem(at: install, to: partial)
                    try fm.moveItem(at: partial, to: moved)
                }
                try fm.removeItem(at: install)
            }
        }
        if let path { try Data((path + "\n").utf8).write(to: folderFile, options: .atomic) } else { try? fm.removeItem(at: folderFile) }
    }

    /// True when the folder is there and this Noodle made it. Nothing is written to or deleted from it otherwise.
    public var folderReady: Bool {
        guard let folder = folder() else { return true }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        return Self.isPlainFolder(url) && owner() != nil && Self.text(url.appendingPathComponent(Self.ownerName)) == owner()
    }

    /// Nil when a job of this kind has its folder, else why it waits. Jobs never recreate a missing folder: its drive is
    /// most likely unplugged, and they would fill the boot disk.
    public func missingFolder(_ kind: RunnerKind) -> String? {
        if kind == .linux, hasOwnCachePath { return RunnerCache.missingRoot(cacheRoot()) }
        guard let folder = folder() else { return nil }
        guard folderReady else {
            return "The runner folder \(folder) is missing, so jobs wait. Connect its drive, "
                + "or run `noodle runners folder --reset` to use this Mac again."
        }
        // Deleted by hand: only this last folder is made again, never the ones above it.
        if kind == .linux { try? FileManager.default.createDirectory(atPath: folder + "/caches", withIntermediateDirectories: false) }
        return nil
    }

    // MARK: - Ownership

    /// A random name for this data folder, kept for good, so a folder used before can be chosen again.
    private func owner() -> String? { Self.text(ownerFile) }

    private func claim(_ target: URL) throws {
        let fm = FileManager.default
        if owner() == nil { try Data((UUID().uuidString + "\n").utf8).write(to: ownerFile, options: .atomic) }
        let mark = target.appendingPathComponent(Self.ownerName)
        var info = stat()
        if lstat(target.path, &info) == 0 {
            guard Self.isPlainFolder(target) else { throw RunnerFolderError.notOurs(target.path) }
            if Self.text(mark) == owner() { return }
            guard try fm.contentsOfDirectory(atPath: target.path).isEmpty else { throw RunnerFolderError.notOurs(target.path) }
        } else {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
        }
        try Data(((owner() ?? "") + "\n").utf8).write(to: mark, options: .atomic)
    }

    private static func text(_ file: URL) -> String? {
        let text = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func isPlainFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        var x = stat(), y = stat()
        return stat(a.path, &x) == 0 && stat(b.path, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    /// True when `inner` is `outer` or a folder below it.
    private static func contains(_ outer: URL, _ inner: URL) -> Bool {
        var at = inner.resolvingSymlinksInPath().standardizedFileURL
        while at.path != "/" {
            if same(at, outer) { return true }
            at = at.deletingLastPathComponent()
        }
        return false
    }
}
