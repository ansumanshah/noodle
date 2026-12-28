import Darwin
import Foundation
import NoodleCore

struct MachineSnapshot: Codable, Equatable {
    let name: String
    let date: Date
}

/// Snapshots of one Linux machine: APFS clones of its disk in `machines/NAME/snapshots/SNAPSHOT`. Only the disk is kept.
/// CPUs, memory and the shared folder are the machine's. Except for `list`, `ownBytes` and `delete`, the caller holds
/// the machine off.
struct MachineSnapshots {
    /// The disk a restore replaced, so a restore can be taken back.
    static let beforeRestore = "before-restore"

    let machine: URL
    var fileSystem: (URL) -> String = MachineSnapshots.fileSystemType
    var clone: (URL, URL) throws -> Void = MachineSnapshots.cloneFile

    /// After a snapshot or a clone even overwriting an old file takes new space, and a guest without any sees disk errors.
    static let leastFree: Int64 = 2 << 30
    var freeSpace: (URL) -> Int64? = { DiskSpace.free(at: $0.path) }

    var disk: URL { machine.appendingPathComponent("disk.img") }
    private var folder: URL { machine.appendingPathComponent("snapshots", isDirectory: true) }
    private var draft: URL { folder.appendingPathComponent(".draft", isDirectory: true) }
    /// The two halves of a restore. While `incoming` exists the restore has not happened; once it has become the disk,
    /// `replaced` is the whole old disk and only waits for its name.
    private var incoming: URL { machine.appendingPathComponent(".restore.img") }
    private var replaced: URL { folder.appendingPathComponent(".replaced", isDirectory: true) }

    static func fileSystemType(of url: URL) -> String {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return "unknown" }
        return withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// No fallback to copying: a sparse 20 GiB disk could fill the Mac.
    static func cloneFile(_ source: URL, to target: URL) throws {
        guard clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 else { throw failure("cannot clone \(source.lastPathComponent)") }
        BackupExclusion.exclude(target)
    }

    static func failure(_ what: String) -> CLIError { CLIError("\(what): \(String(cString: strerror(errno)))") }

    private func move(_ source: URL, to target: URL) throws {
        guard rename(source.path, target.path) == 0 else { throw Self.failure("cannot save \(target.lastPathComponent)") }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func remove(_ url: URL) throws { if exists(url) { try FileManager.default.removeItem(at: url) } }
    private func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    func requireAPFS() throws {
        let type = fileSystem(machine)
        guard type == "apfs" else { throw CLIError("snapshots and clones need an APFS disk, and this machine is on \(type)") }
    }

    /// Not asked before a restore: a machine with a snapshot already needs new space for every change.
    func requireRoom() throws {
        guard let free = freeSpace(machine), free < Self.leastFree else { return }
        throw CLIError("only \(fmtBytes(UInt64(max(0, free)))) free on this disk, and it takes \(fmtBytes(UInt64(Self.leastFree))): "
            + "after a snapshot or a copy, every change in the machine needs new space. Free some and try again.")
    }

    func disk(of name: String) throws -> URL {
        let file = folder.appendingPathComponent(name).appendingPathComponent("disk.img")
        guard validName(name), exists(file) else {
            throw CLIError("no snapshot named \(name). See `noodle machine snapshots \(machine.lastPathComponent)`.")
        }
        return file
    }

    /// Newest first.
    func list() -> [MachineSnapshot] {
        names().filter(validName).compactMap { name in
            (try? Data(contentsOf: folder.appendingPathComponent(name).appendingPathComponent("snapshot.json")))
                .flatMap { try? JSONDecoder().decode(MachineSnapshot.self, from: $0) }
        }
        .sorted { $0.date > $1.date }
    }

    /// The date of the kept disk that restoring `name` would delete.
    func keptDiskLost(restoring name: String) -> Date? {
        name == Self.beforeRestore ? nil : list().first { $0.name == Self.beforeRestore }?.date
    }

    func nextName() -> String {
        let used = Set(names())
        var number = 1
        while used.contains("snapshot-\(number)") { number += 1 }
        return "snapshot-\(number)"
    }

    func requireFree(_ name: String) throws {
        guard validName(name) else { throw CLIError.usage("a snapshot name has lowercase letters, digits and dashes: \(name)") }
        guard name != Self.beforeRestore else { throw CLIError.usage("\(name) is the name of the disk a restore replaced. Choose another.") }
        guard !exists(folder.appendingPathComponent(name)) else { throw CLIError("a snapshot named \(name) already exists") }
    }

    /// Clones aside and publishes with one rename, so a snapshot cut short is never listed.
    func take(_ name: String) throws {
        try requireAPFS()
        try requireRoom()
        try recover()
        try requireFree(name)
        do {
            try fill(draft, name: name)
            try move(draft, to: folder.appendingPathComponent(name))
        } catch {
            try? remove(draft)
            throw error
        }
    }

    private func fill(_ target: URL, name: String) throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(MachineSnapshot(name: name, date: Date())).write(to: target.appendingPathComponent("snapshot.json"))
        try clone(disk, target.appendingPathComponent("disk.img"))
    }

    /// Safe while the machine runs: a snapshot shares no file with it.
    func delete(_ name: String) throws {
        try discard(disk(of: name).deletingLastPathComponent())
        rmdir(folder.path)   // only when empty
    }

    /// Unlisted by one rename first, so a delete cut short leaves no half snapshot. `recover` removes what is left.
    private func discard(_ snapshot: URL) throws {
        let aside = folder.appendingPathComponent(".deleted-\(UUID().uuidString)")
        try move(snapshot, to: aside)
        try? remove(aside)
    }

    /// Both disks are cloned before anything changes, and one rename swaps the machine's disk, so it is always whole.
    /// An earlier `before-restore` goes only after that rename.
    func restore(_ name: String) throws {
        try requireAPFS()
        try recover()
        let saved = try disk(of: name)
        do {
            try clone(saved, incoming)
            try fill(replaced, name: Self.beforeRestore)
            try move(incoming, to: disk)
        } catch {
            try? recover()
            throw error
        }
        try nameReplacedDisk()
    }

    private func nameReplacedDisk() throws {
        let target = folder.appendingPathComponent(Self.beforeRestore)
        if exists(target) { try discard(target) }
        try move(replaced, to: target)
    }

    var hasLeftovers: Bool { exists(incoming) || names().contains { $0.hasPrefix(".") } }

    /// Undoes or finishes a restore that was cut short, and frees what an unfinished snapshot or delete left.
    func recover() throws {
        if exists(incoming) {
            // `replaced` first: without `incoming` beside it, it would count as a finished restore.
            try remove(replaced)
            try remove(incoming)
        } else if exists(replaced) {
            try nameReplacedDisk()
        }
        for name in names() where name.hasPrefix(".") { try? remove(folder.appendingPathComponent(name)) }
    }

    /// Bytes no other clone shares: what deleting the snapshot frees.
    func ownBytes(_ name: String) -> UInt64 {
        guard let file = try? disk(of: name) else { return 0 }
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 16)
        let result = buffer.withUnsafeMutableBytes {
            getattrlist(file.path, &wanted, $0.baseAddress, $0.count, UInt32(FSOPT_ATTR_CMN_EXTENDED))
        }
        guard result == 0 else { return 0 }
        return UInt64(max(0, buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }))
    }
}
