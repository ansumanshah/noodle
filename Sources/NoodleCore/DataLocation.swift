import Darwin
import Foundation

/// Where Noodle's data folder lives after `noodle storage move`. One line in a file outside the data folder, so the
/// daemon, the CLI and the app all find the moved folder, and a disconnected disk is reported instead of replaced.
/// `NOODLE_HOME`, when set, wins over it.
public enum DataLocation {
    public enum Stored: Equatable { case none, folder(URL), invalid(String) }

    /// `NOODLE_LOCATION_FILE` exists for tests, so they never read or write the user's own file.
    public static func file(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let f = environment["NOODLE_LOCATION_FILE"], !f.isEmpty { return URL(fileURLWithPath: (f as NSString).expandingTildeInPath) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Noodle/data-folder")
    }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".noodle", isDirectory: true)
    }

    /// No file means the default folder. A file Noodle cannot use is an error, never a silent fall back to `~/.noodle`.
    public static func stored(_ file: URL) -> Stored {
        guard FileManager.default.fileExists(atPath: file.path) else { return .none }
        let fix = "Fix or delete that file, then start Noodle again (without it Noodle uses ~/.noodle)."
        guard let s = try? String(contentsOf: file, encoding: .utf8) else { return .invalid("Noodle cannot read its data folder location in \(file.path). \(fix)") }
        let path = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), !path.contains("\n") else {
            return .invalid("\(file.path) does not hold a folder path for Noodle's data. \(fix)")
        }
        return .folder(URL(fileURLWithPath: path, isDirectory: true))
    }

    public static func read(_ file: URL) -> URL? {
        if case .folder(let url) = stored(file) { return url }
        return nil
    }

    /// nil, or the default folder, removes the file so Noodle goes back to `~/.noodle`.
    public static func write(_ root: URL?, to file: URL) throws {
        let fm = FileManager.default
        guard let root, root.standardizedFileURL.path != defaultRoot.standardizedFileURL.path else {
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file); flush(file.deletingLastPathComponent()) }
            return
        }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((root.standardizedFileURL.path + "\n").utf8).write(to: file, options: .atomic)
        flush(file); flush(file.deletingLastPathComponent())
    }

    /// The old folder is deleted next, maybe on another disk: a power cut must not leave this file naming it.
    private static func flush(_ url: URL) {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
    }

    /// Why a stored folder cannot be used: it is gone, or it sits under `/Volumes/<disk>` while that disk is not
    /// mounted (a leftover folder on the startup disk does not count). nil when it is usable.
    public static func unavailable(_ root: URL) -> String? {
        guard FileManager.default.fileExists(atPath: root.path) else { return missingMessage(root) }
        let parts = root.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return nil }
        var fs = statfs()
        guard statfs(root.path, &fs) == 0 else { return missingMessage(root) }
        let mount = withUnsafeBytes(of: fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return mount == "/Volumes/" + parts[2] ? nil : missingMessage(root)
    }

    /// Said when the stored folder is gone, usually because its disk is not connected.
    public static func missingMessage(_ root: URL) -> String {
        "Noodle's data folder is missing: \(root.path). If it is on an external disk, connect that disk and start Noodle again. "
            + "Noodle did not create a new, empty data folder."
    }

    /// Points a LaunchAgent plist's paths (log files, `NOODLE_HOME`) from one data folder to another. Returns whether it
    /// changed anything; a missing plist is left alone.
    @discardableResult
    public static func repointAgent(_ plist: URL, from old: URL, to new: URL) throws -> Bool {
        guard let data = FileManager.default.contents(atPath: plist.path) else { return false }
        guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        let from = old.standardizedFileURL.path, to = new.standardizedFileURL.path
        var changed = false
        func swap(_ value: Any) -> Any {
            switch value {
            case let s as String where s == from || s.hasPrefix(from + "/"):
                changed = true
                return to + s.dropFirst(from.count)
            case let d as [String: Any]: return d.mapValues(swap)
            case let a as [Any]: return a.map(swap)
            default: return value
            }
        }
        let updated = dict.mapValues(swap)
        guard changed else { return false }
        try PropertyListSerialization.data(fromPropertyList: updated, format: .xml, options: 0).write(to: plist, options: .atomic)
        return true
    }
}
