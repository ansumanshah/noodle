import Darwin
import Foundation
import NoodleCore

extension Engine {
    /// The `noodle` command that belongs to this engine. Resolved from the real executable path, never argv[0] (which may be relative).
    /// In an app bundle, `Contents/MacOS` holds the GUI binary `Noodle`, which a case-insensitive lookup of `noodle` would hit,
    /// so the CLI comes from `Contents/Helpers`. Elsewhere it must be a sibling whose on-disk name is exactly `noodle`.
    nonisolated static func commandLineURL() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return commandLineURL(executable: URL(fileURLWithPath: String(cBuffer: buffer)).resolvingSymlinksInPath())
    }

    nonisolated static func commandLineURL(executable exe: URL) -> URL? {
        let fm = FileManager.default
        let dir = exe.deletingLastPathComponent()
        let inBundle = dir.lastPathComponent == "MacOS" && dir.deletingLastPathComponent().lastPathComponent == "Contents"
        let helperDir = inBundle ? dir.deletingLastPathComponent().appendingPathComponent("Helpers") : dir
        guard (try? fm.contentsOfDirectory(atPath: helperDir.path))?.contains("noodle") == true else { return nil }
        let candidate = helperDir.appendingPathComponent("noodle").resolvingSymlinksInPath()
        guard helperDir.lastPathComponent != "MacOS", fm.isExecutableFile(atPath: candidate.path) else { return nil }
        func inode(_ url: URL) -> UInt64? { (try? fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? UInt64) ?? nil }
        guard let mine = inode(exe), let theirs = inode(candidate), mine != theirs else { return nil }
        return candidate
    }
}
