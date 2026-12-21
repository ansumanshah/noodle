import Foundation
import NoodleModels

/// What Apply did, file by file.
struct ChatAgentApplyReport: Equatable, Sendable {
    var applied: [String] = []
    /// Path and the plain reason it was left alone.
    var skipped: [(path: String, reason: String)] = []

    static func == (a: Self, b: Self) -> Bool {
        a.applied == b.applied && a.skipped.map(\.path) == b.skipped.map(\.path) && a.skipped.map(\.reason) == b.skipped.map(\.reason)
    }
}

extension ChatAgentWorkspace {
    /// Copies `changes` from the copy back to the live folder. Never commits, never touches a path outside the list,
    /// never follows a link out of the folder, and skips files the person changed after the copy was made.
    /// Applied paths join the baseline, so the next review shows only newer changes.
    mutating func apply(_ changes: [ChatAgentChange]) -> ChatAgentApplyReport {
        var report = ChatAgentApplyReport()
        for change in changes {
            do {
                try apply(change)
                baseline[change.path] = try Self.fingerprint(work.appendingPathComponent(change.path).path)
                report.applied.append(change.path)
            } catch {
                report.skipped.append((change.path, error.localizedDescription))
            }
        }
        return report
    }

    private func apply(_ change: ChatAgentChange) throws {
        let parts = try Self.components(change.path)
        let target = try Self.inside(source, parts, creating: change.kind != .deleted)
        guard try Self.fingerprint(target.path) == baseline[change.path] else {
            throw ModelToolError(String(localized: "Changed in your folder since the copy, so it was left as it is."))
        }
        let fm = FileManager.default
        if change.kind == .deleted {
            try fm.removeItem(at: target)
            return
        }
        let copy = try Self.inside(work, parts, creating: false)
        try Self.copyRegularFile(copy, to: target)
    }

    static let maximumApplyBytes: Int64 = 100_000_000

    /// Copies one regular file without following a link at the last step: the open itself refuses a link (`O_NOFOLLOW`)
    /// and `fstat` checks the file that was opened, so a swap after the check cannot point it at a Mac file.
    /// Streams in 1 MB pieces into a temporary file beside the target, then renames it into place.
    static func copyRegularFile(_ copy: URL, to target: URL) throws {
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
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".noodle-apply-\(UUID().uuidString)")
        // Keep the executable bit, drop setuid and friends.
        let output = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, info.st_mode & 0o777)
        guard output >= 0 else { throw ModelToolError(String(localized: "Could not write in your folder.")) }
        var done = false
        defer { if !done { unlink(temporary.path) } }
        do {
            defer { close(output) }
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
                guard count >= 0 else { throw ModelToolError(String(localized: "Could not read the agent’s copy.")) }
                if count == 0 { break }
                let written = buffer.withUnsafeBytes { write(output, $0.baseAddress, count) }
                guard written == count else { throw ModelToolError(String(localized: "Could not write in your folder.")) }
            }
        }
        guard rename(temporary.path, target.path) == 0 else { throw ModelToolError(String(localized: "Could not write in your folder.")) }
        done = true
    }

    /// Splits a relative path and refuses anything that could climb out: absolute, `..`, empty or `.` parts.
    static func components(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.hasPrefix("/"), !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }),
              !skipped.contains(parts[0]),
              !parts.contains(where: { $0.lowercased() == ".git" }) else {
            throw ModelToolError(String(localized: "\(path) is outside the folder, so it was not applied."))
        }
        return parts
    }

    /// The URL of `parts` under `folder`, after checking that no folder on the way is a link.
    /// With `creating`, missing folders on the way are made (only after the check).
    static func inside(_ folder: URL, _ parts: [String], creating: Bool) throws -> URL {
        let fm = FileManager.default
        var current = folder.standardizedFileURL
        for part in parts.dropLast() {
            current.appendPathComponent(part)
            switch (try? fm.attributesOfItem(atPath: current.path))?[.type] as? FileAttributeType {
            case .typeDirectory?: continue
            case nil where creating: try fm.createDirectory(at: current, withIntermediateDirectories: false)
            default: throw ModelToolError(String(localized: "A folder on the way to \(parts.joined(separator: "/")) is a link or a file, so it was not applied."))
            }
        }
        return current.appendingPathComponent(parts[parts.count - 1])
    }
}
