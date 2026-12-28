import Foundation

/// A Dockerfile read from disk with the `.dockerignore` a build would use, for the CLI and the app.
/// Symlinks resolve first, only regular files are read, and never more than `sizeLimit` bytes.
public struct DockerfileFolder: Sendable, Equatable {
    public enum FileError: Error, Equatable, LocalizedError {
        case noDockerfile(String), notRegular(String), tooLarge(String), notText(String), readOnly(String), outsideFolder(String)
        public var errorDescription: String? {
            switch self {
            case .noDockerfile(let path): "No Dockerfile or Containerfile in \(path)."
            case .notRegular(let path): "\(path) is not a regular file."
            case .tooLarge(let path): "\(path) is larger than 1 MB, too large for a Dockerfile."
            case .notText(let path): "\(path) is not a text file."
            case .readOnly(let path): "\(path) is read-only, so Noodle cannot change it."
            case .outsideFolder(let path): "\(path) is outside the project folder, so Noodle will not change it."
            }
        }
    }

    public static let sizeLimit = 1_048_576

    /// The real file, symlinks resolved.
    public let file: URL
    public let text: String
    public let dockerignore: String?
    /// Set when a `.dockerignore` exists but could not be read, so no rule guesses about it.
    public let dockerignoreUnreadable: Bool
    /// `<Dockerfile>.dockerignore` beside the file when present, else `.dockerignore` in its folder; symlinks resolved.
    public let dockerignoreURL: URL

    public var folder: URL { file.deletingLastPathComponent() }

    /// The regular file `url` names, or the Dockerfile or Containerfile inside a folder; nil for anything else.
    public static func resolve(_ url: URL, fileManager: FileManager = .default) -> URL? {
        guard url.isFileURL else { return nil }
        let real = url.resolvingSymlinksInPath()
        let found = kind(of: real, fileManager)
        if found == .typeRegular { return real }
        guard found == .typeDirectory else { return nil }
        return ["Dockerfile", "Containerfile"].map { real.appending(path: $0).resolvingSymlinksInPath() }
            .first { kind(of: $0, fileManager) == .typeRegular }
    }

    public static func read(_ url: URL, fileManager: FileManager = .default) throws -> DockerfileFolder {
        guard let file = resolve(url, fileManager: fileManager) else { throw FileError.noDockerfile(url.path) }
        guard let text = String(data: try readRegular(file, fileManager), encoding: .utf8) else { throw FileError.notText(file.path) }
        let own = file.appendingPathExtension("dockerignore")
        let ignoreURL = (kind(of: own, fileManager) != nil ? own : file.deletingLastPathComponent().appending(path: ".dockerignore"))
            .resolvingSymlinksInPath()
        var ignore: String?
        var unreadable = false
        if kind(of: ignoreURL, fileManager) != nil {
            ignore = (try? readRegular(ignoreURL, fileManager)).flatMap { String(data: $0, encoding: .utf8) }
            unreadable = ignore == nil
        }
        return DockerfileFolder(file: file, text: text, dockerignore: ignore, dockerignoreUnreadable: unreadable,
                                dockerignoreURL: ignoreURL)
    }

    public var findings: [DockerfileFinding] {
        let all = DockerfileCheck.run(text, dockerignore: dockerignoreUnreadable ? "" : dockerignore)
        return dockerignoreUnreadable ? all.filter { $0.rule != .dockerignore } : all
    }

    /// The file a fix writes to.
    public func url(for target: DockerfileFix.File) -> URL { target == .dockerfile ? file : dockerignoreURL }

    /// The current text of the file a fix writes to; empty for a `.dockerignore` not yet made.
    public func text(for target: DockerfileFix.File) -> String { target == .dockerfile ? text : dockerignore ?? "" }

    /// Replaces the real file behind `url` atomically, keeping its permissions and attributes; creates it when missing.
    /// With `within`, a file whose real location is outside that folder (a symlink pointing away) is refused.
    public static func write(_ text: String, to url: URL, within folder: URL? = nil, fileManager: FileManager = .default) throws {
        let target = url.resolvingSymlinksInPath()
        if let folder, !target.standardizedFileURL.path.hasPrefix(folder.resolvingSymlinksInPath().standardizedFileURL.path + "/") {
            throw FileError.outsideFolder(target.path)
        }
        let data = Data(text.utf8)
        guard let found = kind(of: target, fileManager) else {
            try data.write(to: target, options: .withoutOverwriting)
            return
        }
        guard found == .typeRegular else { throw FileError.notRegular(target.path) }
        guard fileManager.isWritableFile(atPath: target.path) else { throw FileError.readOnly(target.path) }
        let permissions = try fileManager.attributesOfItem(atPath: target.path)[.posixPermissions]
        let scratch = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fileManager.removeItem(at: scratch) }
        let staged = scratch.appending(path: target.lastPathComponent)
        try data.write(to: staged)
        // By default this keeps the original's permissions, dates and extended attributes.
        _ = try fileManager.replaceItemAt(target, withItemAt: staged)
        // It drops the permissions of a file whose group the user is not in, as in /tmp.
        if let permissions { try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
    }

    /// What sits at `url` without following a final symlink; nil when nothing does.
    private static func kind(of url: URL, _ fileManager: FileManager) -> FileAttributeType? {
        (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// At most `sizeLimit` bytes of a regular file, read through a handle so a device or pipe cannot stall it.
    private static func readRegular(_ url: URL, _ fileManager: FileManager) throws -> Data {
        guard kind(of: url, fileManager) == .typeRegular else { throw FileError.notRegular(url.path) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: sizeLimit + 1) ?? Data()
        guard data.count <= sizeLimit else { throw FileError.tooLarge(url.path) }
        return data
    }
}
