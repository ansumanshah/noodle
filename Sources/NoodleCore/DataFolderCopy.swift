import Darwin
import Foundation
import Synchronization

/// The copy, check and disk probes behind `DataFolderMove`.
public enum DataFolderCopy {
    /// `run/` holds the socket and lock of the stopped daemon; it is recreated empty at the next start.
    static let skipped: Set<String> = ["run"]
    /// Set by the CLI's Ctrl-C handler; the copy stops at the next file and the move undoes itself.
    public static let cancelled = Atomic<Bool>(false)

    /// Copies the folder tree, cloning each file where both sides are on one APFS disk (`cp -c`) and keeping sparse
    /// files sparse otherwise. Sockets and other special files are skipped: they belong to stopped processes.
    public static func copy(_ source: URL, _ target: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (relative, kind) in try entries(source) {
            if cancelled.load(ordering: .relaxed) { throw CocoaError(.userCancelled) }
            let from = source.appendingPathComponent(relative), to = target.appendingPathComponent(relative)
            switch kind {
            case .directory:
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
            case .file, .link:
                let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_DATA_SPARSE | COPYFILE_NOFOLLOW)
                guard copyfile(from.path, to.path, nil, flags) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "\(relative): \(String(cString: strerror(errno)))"])
                }
            }
        }
    }

    enum Kind { case directory, file, link }

    /// Writes every copied file to the disk (`fsync`), then asks the drive to empty its own cache (`F_FULLFSYNC` on the last file).
    public static func flush(_ target: URL) throws {
        func fail(_ path: String) -> NSError {
            NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "cannot flush \(path): \(String(cString: strerror(errno)))"])
        }
        let files = try entries(target).filter { $0.1 == .file }.map { target.appendingPathComponent($0.0).path }
        for (i, path) in files.enumerated() {
            let fd = open(path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw fail(path) }
            defer { close(fd) }
            guard fsync(fd) == 0 else { throw fail(path) }
            // One F_FULLFSYNC flushes the drive's cache for everything written before it.
            if i == files.count - 1, fcntl(fd, F_FULLFSYNC) != 0 { throw fail(path) }
        }
    }

    /// The daemon's own lock (`run/noodled.lock`, `flock`). Holding it keeps any noodled from starting in `folder`;
    /// nil means a daemon still holds it. Release it with `unlock`.
    public static func lock(_ folder: URL) -> Int32? {
        let run = folder.appendingPathComponent("run", isDirectory: true)
        try? FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let fd = open(run.appendingPathComponent("noodled.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        return fd
    }

    /// Unlocks before closing: a program this process is starting at that moment shares the lock for an instant, so a
    /// close alone can leave it held, and the daemon started next would refuse to run.
    public static func unlock(_ fd: Int32) {
        _ = flock(fd, LOCK_UN)
        close(fd)
    }

    /// Every entry under `root` in walk order (parents first), as relative paths.
    static func entries(_ root: URL) throws -> [(String, Kind)] {
        var out: [(String, Kind)] = []
        func walk(_ dir: String) throws {
            let base = dir.isEmpty ? root.path : root.path + "/" + dir
            for name in try FileManager.default.contentsOfDirectory(atPath: base).sorted() {
                if dir.isEmpty, skipped.contains(name) || name == ".DS_Store" { continue }
                let relative = dir.isEmpty ? name : dir + "/" + name
                var st = stat()
                guard lstat(base + "/" + name, &st) == 0 else { continue }
                switch st.st_mode & S_IFMT {
                case S_IFDIR: out.append((relative, .directory)); try walk(relative)
                case S_IFREG: out.append((relative, .file))
                case S_IFLNK: out.append((relative, .link))
                default: continue
                }
            }
        }
        try walk("")
        return out
    }

    /// Size, modification time and file number of every file and link, to notice a program saving into the old folder.
    static func stamps(_ root: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for (relative, kind) in try entries(root) where kind != .directory {
            var st = stat()
            guard lstat(root.path + "/" + relative, &st) == 0 else { continue }
            out[relative] = "\(st.st_size) \(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec) \(st.st_ino)"
        }
        return out
    }

    /// The first file added, changed or removed since `before`, or nil.
    static func changed(_ root: URL, since before: [String: String]) -> String? {
        guard let now = try? stamps(root) else { return root.lastPathComponent }
        return Set(now.keys).union(before.keys).filter { now[$0] != before[$0] }.min()
    }

    /// nil when the copy matches: the same entries, the same sizes, the same link targets, and the same bytes for
    /// files up to 4 MB (settings, catalogs, state).
    /// shortcut: large files (data.img, blobs, models) are compared by size only; hash them if a copy ever lies.
    public static func mismatch(_ source: URL, _ target: URL) -> String? {
        guard let a = try? entries(source) else { return "cannot read \(source.path)" }
        guard let b = try? entries(target) else { return "cannot read \(target.path)" }
        guard a.map(\.0) == b.map(\.0) else {
            let missing = Set(a.map(\.0)).subtracting(b.map(\.0)).min() ?? Set(b.map(\.0)).subtracting(a.map(\.0)).min() ?? "?"
            return "\(missing) differs"
        }
        let fm = FileManager.default
        for (relative, kind) in a where kind != .directory {
            let x = source.appendingPathComponent(relative).path, y = target.appendingPathComponent(relative).path
            if kind == .link {
                if (try? fm.destinationOfSymbolicLink(atPath: x)) != (try? fm.destinationOfSymbolicLink(atPath: y)) { return "\(relative) points elsewhere" }
                continue
            }
            var sx = stat(), sy = stat()
            guard stat(x, &sx) == 0, stat(y, &sy) == 0, sx.st_size == sy.st_size else { return "\(relative) has a different size" }
            if sx.st_size <= 4 << 20, fm.contents(atPath: x) != fm.contents(atPath: y) { return "\(relative) has different contents" }
        }
        return nil
    }

    /// Undo a copy: the folder when the move created it, otherwise only what it put in the empty folder.
    static func removeCopy(_ target: URL, wholeFolder: Bool) {
        let fm = FileManager.default
        if wholeFolder { try? fm.removeItem(at: target); return }
        for name in (try? fm.contentsOfDirectory(atPath: target.path)) ?? [] where name != ".DS_Store" {
            try? fm.removeItem(at: target.appendingPathComponent(name))
        }
    }

    /// The folder itself, or its closest parent that exists, which tells which disk a new folder lands on.
    static func nearestExisting(_ url: URL) -> URL {
        var u = url
        while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u = u.deletingLastPathComponent() }
        return u
    }

    public static func volume(_ url: URL) -> DataFolderMove.Volume? {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else { return nil }
        let type = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return .init(type: type, local: fs.f_flags & UInt32(MNT_LOCAL) != 0, free: Int64(fs.f_bavail) * Int64(fs.f_bsize), device: fs.f_fsid.val.0)
    }
}
