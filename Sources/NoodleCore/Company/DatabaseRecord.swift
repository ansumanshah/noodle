import Foundation
import OSLog

/// Which database was opened, when and by whom. Never a password, a query or a row (ADR 0050).
public struct DatabaseOpening: Codable, Sendable, Equatable {
    public enum Opener: String, Codable, Sendable { case app, command, agent }
    public var time: Date
    public var by: Opener
    public var kind: String
    /// Empty for a file.
    public var host: String
    /// The database's name, or the path of a file.
    public var database: String
    /// False when the company does not allow it, and it stayed closed.
    public var allowed: Bool

    public init(time: Date = .now, by: Opener, kind: String, host: String, database: String, allowed: Bool) {
        self.time = time; self.by = by; self.kind = kind; self.host = host; self.database = database; self.allowed = allowed
    }
}

/// One line of JSON per opening, in a file only its owner can read.
public struct DatabaseRecord: Sendable {
    /// Room for several thousand openings. The file before is kept beside it.
    static let mostBytes = 1 << 20

    let file: URL?
    public init(folder: URL?) { file = folder?.appendingPathComponent("opened.jsonl") }

    /// In Noodle's data folder, or nowhere while the disk it was moved to is away.
    public static var live: DatabaseRecord {
        let paths = NoodlePaths.resolve()
        return DatabaseRecord(folder: paths.locationProblem == nil ? paths.root.appendingPathComponent("databases", isDirectory: true) : nil)
    }

    private var older: URL? { file?.appendingPathExtension("old") }

    /// A record that cannot be written does not stop anyone. On a managed Mac the opening also goes to the system log, which a company can collect.
    public func add(_ opening: DatabaseOpening) {
        guard let line = try? Self.encoder.encode(opening) else { return }
        if CompanySettings.current.isManaged {
            Logger(subsystem: CompanySettings.domain, category: "databases").notice("\(String(decoding: line, as: UTF8.self), privacy: .public)")
        }
        guard let file, let older else { return }
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // One at a time: the app and a command can add at the same moment, and both would move a full file aside.
        let lock = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        defer { if lock >= 0 { close(lock) } }
        if lock >= 0 { flock(lock, LOCK_EX) }
        var info = stat()
        if lstat(file.path, &info) == 0, info.st_size > Self.mostBytes { rename(file.path, older.path) }
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        let bytes = line + Data("\n".utf8)
        _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }

    /// The newest first.
    public func latest(_ count: Int) -> [DatabaseOpening] {
        var found: [DatabaseOpening] = []
        for file in [file, older].compactMap(\.self) where found.count < count {
            guard let data = try? Data(contentsOf: file) else { continue }
            for line in data.split(separator: UInt8(ascii: "\n")).reversed() where found.count < count {
                if let opening = try? Self.decoder.decode(DatabaseOpening.self, from: line) { found.append(opening) }
            }
        }
        return found
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
