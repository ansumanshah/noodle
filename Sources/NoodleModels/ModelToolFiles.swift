import Foundation

public struct ModelToolError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Paths inside the folders the user added to a chat. Everything is resolved with `realpath`, so `..` and symlinks
/// that leave the folder are refused.
public enum ModelToolFiles {
    /// Atomic replace gives the file new permissions, so an existing file's mode (an executable script, a 0600 secret) is put back.
    public static func replace(_ path: String, with data: Data) throws {
        let mode = try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        if let mode { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }
    }

    public static let maximumFileBytes = 1_048_576

    private static func real(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    private static func inside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The resolved path and the added folder that holds it. `creating` allows a file that does not exist yet,
    /// as long as its parent resolves inside a folder and nothing (not even a dangling link) sits at the name.
    public static func resolve(_ path: String, in folders: [String], creating: Bool = false) throws -> (path: String, folder: String) {
        let outside = ModelToolError(String(localized: "That path is outside the folders you added to this chat."))
        guard !folders.isEmpty else { throw ModelToolError(String(localized: "Add a folder to this chat first.")) }
        let absolute = path.hasPrefix("/") ? path : (folders[0] as NSString).appendingPathComponent(path)
        let roots = folders.compactMap { folder in real(folder).map { (real: $0, folder: folder) } }
        if let resolved = real(absolute) {
            guard let root = roots.first(where: { inside(resolved, $0.real) }) else { throw outside }
            return (resolved, root.folder)
        }
        guard creating else { throw ModelToolError(String(localized: "There is no file at \((path as NSString).lastPathComponent).")) }
        let name = (absolute as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != "..",
              let parent = real((absolute as NSString).deletingLastPathComponent) else {
            throw ModelToolError(String(localized: "That folder does not exist."))
        }
        let resolved = (parent as NSString).appendingPathComponent(name)
        var info = stat()
        // A dangling symlink at the name would send the write wherever it points.
        guard lstat(resolved, &info) != 0 else { throw outside }
        guard let root = roots.first(where: { inside(resolved, $0.real) }) else { throw outside }
        return (resolved, root.folder)
    }

    public static func list(_ path: String, folders: [String]) throws -> (text: String, count: Int, name: String) {
        let resolved = try resolve(path.isEmpty ? folders.first ?? "" : path, in: folders).path
        let names = try FileManager.default.contentsOfDirectory(atPath: resolved).sorted()
        let lines = names.prefix(500).map { name in
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: (resolved as NSString).appendingPathComponent(name), isDirectory: &isFolder)
            return isFolder.boolValue ? name + "/" : name
        }
        return (lines.joined(separator: "\n"), names.count, (resolved as NSString).lastPathComponent)
    }

    public static func read(_ path: String, folders: [String]) throws -> (text: String, bytes: Int, name: String) {
        let resolved = try resolve(path, in: folders).path
        let data = try contents(of: resolved, folders: folders)
        guard !data.prefix(8_192).contains(0) else { throw ModelToolError(String(localized: "That file is not text.")) }
        return (String(decoding: data, as: UTF8.self), data.count, (resolved as NSString).lastPathComponent)
    }

    /// A regular file's bytes, refused past `maximumFileBytes`. Checks run on the opened descriptor, so a path swapped
    /// for a symlink or a FIFO after `resolve` is refused instead of followed or waited on.
    public static func contents(of path: String, folders: [String], maximum: Int = maximumFileBytes) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP { throw ModelToolError(String(localized: "That path is outside the folders you added to this chat.")) }
            throw ModelToolError(String(localized: "There is no file at \((path as NSString).lastPathComponent)."))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw ModelToolError(String(localized: "That is a folder, not a file."))
        }
        guard info.st_size <= maximum else { throw tooLarge(maximum) }
        var opened = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &opened) == 0,
              case let actual = String(decoding: opened.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
              folders.compactMap(real).contains(where: { inside(actual, $0) }) else {
            throw ModelToolError(String(localized: "That path is outside the folders you added to this chat."))
        }
        // One byte over the cap shows a file that grew after fstat.
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else { throw tooLarge(maximum) }
        return data
    }

    private static func tooLarge(_ maximum: Int) -> ModelToolError {
        let size = ByteCountFormatter.string(fromByteCount: Int64(maximum), countStyle: .file)
        return ModelToolError(String(localized: "That file is larger than \(size)."))
    }

    public static let imageTypes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]

    /// An image file's bytes and MIME type, or nil when the name is not an image type. Same checks as `read`, with its own size cap.
    public static func image(_ path: String, folders: [String], maximum: Int = maximumFileBytes) throws -> (data: Data, mime: String, name: String)? {
        let resolved = try resolve(path, in: folders).path
        guard let mime = imageTypes[(resolved as NSString).pathExtension.lowercased()] else { return nil }
        return (try contents(of: resolved, folders: folders, maximum: maximum), mime, (resolved as NSString).lastPathComponent)
    }

    /// Changed lines as `- old` and `+ new`, in file order, at most `limit` lines. People approve writes from this.
    public static func diff(old: String?, new: String, limit: Int = 5_000) -> String {
        let before = old?.components(separatedBy: "\n") ?? [], after = new.components(separatedBy: "\n")
        func bare(_ lines: [String]) -> [String] { lines.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 } }
        // By byte: Swift calls a semicolon and U+037E equal, and such a change must be shown.
        func bytes(_ lines: [String]) -> [[UInt8]] { lines.map { Array($0.utf8) } }
        if let old, old.utf8.elementsEqual(new.utf8) { return String(localized: "No changes.") }
        if old != nil, bytes(bare(before)) == bytes(bare(after)) { return String(localized: "Only the line endings change.") }
        let beforeBytes = bytes(before), afterBytes = bytes(after)
        var start = 0, end = 0
        while start < min(before.count, after.count), beforeBytes[start] == afterBytes[start] { start += 1 }
        while end < min(before.count, after.count) - start, beforeBytes[before.count - 1 - end] == afterBytes[after.count - 1 - end] { end += 1 }
        let gone = Array(before[start..<(before.count - end)]), added = Array(after[start..<(after.count - end)])
        func more(_ count: Int) -> [String] { count > 0 ? [String(localized: "…and \(count) more lines")] : [] }
        // The line match takes seconds on a large rewrite, so past this size it is all old lines, then all new ones.
        if gone.count * added.count > 6_000_000 {
            let half = limit / 2
            return (gone.prefix(half).map { "- " + $0 } + more(gone.count - half) + added.prefix(half).map { "+ " + $0 } + more(added.count - half))
                .joined(separator: "\n")
        }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in afterBytes[start..<(after.count - end)].difference(from: beforeBytes[start..<(before.count - end)]) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        var lines: [String] = [], i = 0, j = 0
        while i < gone.count || j < added.count {
            if removed.contains(i) { lines.append("- " + gone[i]); i += 1
            } else if inserted.contains(j) { lines.append("+ " + added[j]); j += 1
            } else { i += 1; j += 1 }
        }
        return (lines.prefix(limit) + more(lines.count - limit)).joined(separator: "\n")
    }
}
