import Foundation
import NoodleModels

extension ChatAgentWorkspace {
    /// Moves a file to the Trash, or says why it was kept.
    static func discard(_ file: URL, with trash: (URL) throws -> Void) throws {
        do { try trash(file) } catch {
            throw ModelToolError(String(localized: "Could not be moved to the Trash, so it was kept (\(error.localizedDescription))."))
        }
    }

    /// A changed file keeps the permissions it has in the folder; a new one takes the copy's, without setuid and friends.
    /// Either becomes executable only when the review said it can run code.
    static func mode(of target: URL, copy: mode_t, mayRun: Bool) -> mode_t {
        var live = stat()
        let runs = mayRun && copy & 0o111 != 0
        guard lstat(target.path, &live) == 0 else { return copy & (runs ? 0o755 : 0o644) }
        let kept = live.st_mode & 0o777
        return runs ? kept | (kept & 0o444) >> 2 : kept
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

    /// Puts a copy of `kept` at `target` in one step, made beside it first, but only over what was `expected` there (nil:
    /// nothing). The old file is swapped out and looked at once more: a save that landed after the check goes straight back.
    /// The date becomes now, so build tools see that the file changed.
    static func place(_ kept: URL, at target: URL, replacing expected: String?, beforeReplacing: () throws -> Void) throws {
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".noodle-apply-\(UUID().uuidString)")
        var keepsTemporary = false
        defer { if !keepsTemporary { unlink(temporary.path) } }
        do { try FileManager.default.copyItem(at: kept, to: temporary) } catch {
            throw ModelToolError(String(localized: "Could not write in your folder (\(error.localizedDescription))."))
        }
        _ = utimensat(AT_FDCWD, temporary.path, nil, AT_SYMLINK_NOFOLLOW)
        try beforeReplacing()
        let flags = UInt32(expected == nil ? RENAME_EXCL : RENAME_SWAP)
        if renamex_np(temporary.path, target.path, flags) == 0 {
            guard let expected, (try? fingerprint(temporary.path)) != expected else { return }
            // If the way back fails, or yet another save was swapped out by it, that file stays beside the target.
            keepsTemporary = renamex_np(temporary.path, target.path, flags) != 0
                || (try? fingerprint(temporary.path)) != (try? fingerprint(kept.path))
            throw ModelToolError(String(localized: "Changed in your folder at the same moment, so it was left as it is."))
        }
        // Disks that are not APFS or HFS+ can do neither; there the check above is all there is.
        guard errno == ENOTSUP, rename(temporary.path, target.path) == 0 else {
            throw ModelToolError(String(localized: "Could not write in your folder."))
        }
    }
}
