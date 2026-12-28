import Darwin
import Foundation

/// Repairs a damaged ext4 data disk before a boot. The disk itself is never written: `e2fsck` works on a clone, and only a
/// clone that then checks clean takes its place. The damaged original stays under another name.
public enum DiskRepair {
    /// Kept until the repaired disk has started once: the repair only replayed the journal or corrected counters.
    public static let beforeRepairSuffix = ".before-repair"
    /// Kept until the person deletes it: the repair did anything more, so files may be missing from the repaired disk.
    public static let damagedSuffix = ".damaged-original"
    static let workingSuffix = ".repairing"

    public struct Report: Sendable, Equatable {
        public var original: URL
        /// The repair may have lost data, so the original is worth keeping.
        public var mayHaveLostData: Bool
    }

    // MARK: inspection

    /// True when the kernel recorded errors on this disk, or its first superblock is gone but a backup copy is there.
    public static func isDamaged(_ disk: URL) -> Bool {
        let fd = open(disk.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if let state = superblockState(fd, at: 1024) { return state & 0x2 != 0 }   // EXT4_ERROR_FS
        return superblockState(fd, at: 32768 * 4096) != nil   // the first backup on Noodle's 4 KiB-block disks
    }

    /// `s_state` of the ext4 superblock at `offset`, or nil when there is none.
    private static func superblockState(_ fd: Int32, at offset: off_t) -> UInt16? {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard pread(fd, &bytes, 4, offset + 0x38) == 4, bytes[0] == 0x53, bytes[1] == 0xEF else { return nil }
        return UInt16(bytes[2]) | UInt16(bytes[3]) << 8
    }

    // MARK: repair

    /// Checks `disk` and repairs it when needed. Returns nil when nothing was wrong, and throws with the disk as it was.
    /// Blocks while `e2fsck` runs.
    public static func repair(_ disk: URL, tools: DiskMigration.Tools) throws -> Report? {
        typealias Failure = DiskMigration.Failure
        let disk = disk.resolvingSymlinksInPath()
        try DiskMigration.requireTools(tools)
        try waitForNoOpener(disk)
        var before = stat()
        guard lstat(disk.path, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw Failure("\(disk.path) is not a regular file") }
        let wasDamaged = isDamaged(disk)

        let working = sibling(disk, workingSuffix)
        try? FileManager.default.removeItem(at: working)   // left by a repair that was killed; never the only copy
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: working) } }
        try copy(disk, to: working, info: before)

        let mayHaveLostData: Bool
        if let safe = try repairSafely(working, e2fsck: tools.e2fsck) {
            guard wasDamaged || safe.changed else { return nil }
            mayHaveLostData = !safe.harmless
        } else {
            // The safe pass stops halfway on heavy damage, after it may have dropped the journal and written bad tables over
            // their backups. The full repair starts again from the disk as it was, where both still help.
            try FileManager.default.removeItem(at: working)
            try copy(disk, to: working, info: before)
            try repairFully(working, tools: tools)
            mayHaveLostData = true
        }
        BackupExclusion.exclude(working)
        let final = try DiskMigration.runTool(tools.e2fsck, ["-f", "-n", working.path])
        guard final.status == 0, DiskMigration.inspect(working) == .journaled, !isDamaged(working) else {
            throw Failure("the disk could not be fully repaired (e2fsck exit \(final.status)); it was left as it was. \(tail(final.output))")
        }
        try DiskMigration.syncFile(working)
        try DiskMigration.requireNoOpener(disk)
        try DiskMigration.requireUnchanged(disk, before)

        // The original gets its second name first, so the disk's own path always holds a whole disk.
        let original = try keepOriginal(disk, suffix: mayHaveLostData ? damagedSuffix : beforeRepairSuffix)
        try DiskMigration.syncDirectory(disk.deletingLastPathComponent())
        guard rename(working.path, disk.path) == 0 else {
            throw Failure("could not switch to the repaired disk: \(String(cString: strerror(errno))). The original is intact")
        }
        published = true
        try DiskMigration.syncDirectory(disk.deletingLastPathComponent())
        return Report(original: original, mayHaveLostData: mayHaveLostData)
    }

    /// The repaired disk started, so originals that only needed harmless repairs can go. While a damaged original is kept,
    /// an earlier one may be the better copy, so both stay.
    public static func removeOriginalsAfterStart(of disk: URL) {
        let disk = disk.resolvingSymlinksInPath()
        guard access(sibling(disk, beforeRepairSuffix).path, F_OK) == 0, keptOriginals(of: disk).isEmpty else { return }
        var n = 1
        while unlink(sibling(disk, numbered(beforeRepairSuffix, n)).path) == 0 { n += 1 }
    }

    /// Originals the person has to decide about, for `noodle doctor`. Empty when only a harmless repair awaits its first start.
    public static func keptOriginals(of disk: URL) -> [URL] {
        let disk = disk.resolvingSymlinksInPath()
        let folder = disk.deletingLastPathComponent()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        guard names.contains(where: { $0.hasPrefix(disk.lastPathComponent + damagedSuffix) }) else { return [] }
        return names.filter { name in [damagedSuffix, beforeRepairSuffix].contains { name.hasPrefix(disk.lastPathComponent + $0) } }
            .map(folder.appendingPathComponent)
    }

    // MARK: steps

    private static func sibling(_ disk: URL, _ suffix: String) -> URL {
        disk.deletingLastPathComponent().appendingPathComponent(disk.lastPathComponent + suffix)
    }

    private static func numbered(_ suffix: String, _ n: Int) -> String { n == 1 ? suffix : "\(suffix)-\(n)" }

    /// A VM helper from a killed daemon can hold the disk for a moment, and could still write to it.
    private static func waitForNoOpener(_ disk: URL) throws {
        for _ in 0..<150 {
            if (try? DiskMigration.requireNoOpener(disk)) != nil { return }
            usleep(100_000)
        }
        try DiskMigration.requireNoOpener(disk)
    }

    /// A clone costs no space on APFS. Elsewhere it is a real copy, made only when it fits.
    private static func copy(_ disk: URL, to working: URL, info: stat) throws {
        if clonefile(disk.path, working.path, 0) == 0 { return }
        let needed = UInt64(info.st_blocks) * 512 + DiskMigration.headroom
        let free = DiskMigration.freeBytes(at: disk.deletingLastPathComponent())
        guard free >= needed else {
            throw DiskMigration.Failure("repairing the disk needs \(DiskMigration.mib(needed)) MiB free for a copy, and \(DiskMigration.mib(free)) MiB is free. The disk was left as it was")
        }
        _ = try DiskMigration.sparseCopy(from: disk, to: working, mode: 0o600, progress: { _ in })
    }

    /// The repairs `e2fsck` makes without asking, or nil when it refuses to go on. They can still drop files (a lost inode
    /// clears its name) or an unreadable journal, and exit as "corrected", so its words decide whether they were harmless.
    private static func repairSafely(_ working: URL, e2fsck: URL) throws -> (changed: Bool, harmless: Bool)? {
        var harmless = true
        for attempt in 0..<4 {
            let pass = try DiskMigration.runTool(e2fsck, ["-f", "-p", working.path])
            harmless = harmless && isHarmless(pass.output, disk: working.path)
            if pass.status == 0 { return (attempt > 0, harmless) }
            guard pass.status == 1 || pass.status == 2 else { return nil }
        }
        return nil
    }

    /// True when every line is one of the few that never cost data. An unknown line counts as harm, so the original is kept.
    static func isHarmless(_ output: String, disk: String) -> Bool {
        let known = [#"^recovering journal$"#, #"^\d+/\d+ files \(.*\), \d+/\d+ blocks$"#, #"^clean, "#,
                     #"^Clearing orphaned inode \d+ "#, #"^Truncating orphaned inode \d+ "#,
                     #"^Free (blocks|inodes) count wrong"#, #"^\*+ FILE SYSTEM WAS MODIFIED \*+$"#]
        return output.split(whereSeparator: \.isNewline).allSatisfy { raw in
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(disk + ":") { line = line.dropFirst(disk.count + 1).trimmingCharacters(in: .whitespaces) }
            return line.isEmpty || known.contains { line.range(of: $0, options: .regularExpression) != nil }
        }
    }

    /// Answers yes to every repair, and puts the journal back if the damage took it.
    private static func repairFully(_ working: URL, tools: DiskMigration.Tools) throws {
        for _ in 0..<4 {
            let pass = try DiskMigration.runTool(tools.e2fsck, ["-f", "-y", working.path])
            if pass.status == 0 {
                guard DiskMigration.inspect(working) == .legacy else { return }
                let tune = try DiskMigration.runTool(tools.tune2fs, ["-j", "-J", "size=64", working.path])
                guard tune.status == 0 else { throw DiskMigration.Failure("could not put back the disk's journal; the disk was left as it was. \(tail(tune.output))") }
                return
            }
            guard pass.status == 1 || pass.status == 2 else {
                throw DiskMigration.Failure("the disk is too damaged to repair (e2fsck exit \(pass.status)); it was left as it was. \(tail(pass.output))")
            }
        }
        throw DiskMigration.Failure("the disk still had errors after repeated repairs; it was left as it was")
    }

    private static func keepOriginal(_ disk: URL, suffix: String) throws -> URL {
        var n = 1
        while true {
            let url = sibling(disk, numbered(suffix, n))
            if link(disk.path, url.path) == 0 { return url }
            let code = errno
            if code == ENOTSUP {   // no hard links here (exFAT): a copy keeps it instead
                var info = stat()
                guard lstat(disk.path, &info) == 0 else { throw DiskMigration.Failure("cannot read \(disk.path)") }
                if access(url.path, F_OK) != 0 { try copy(disk, to: url, info: info); return url }
            } else if code != EEXIST {
                throw DiskMigration.Failure("cannot keep the damaged disk as \(url.path): \(String(cString: strerror(code))). Nothing was replaced")
            }
            n += 1
        }
    }

    private static func tail(_ output: String) -> String { String(output.suffix(600)) }
}
