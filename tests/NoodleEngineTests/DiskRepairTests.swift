import Foundation
import Testing
@testable import NoodleCore
import NoodleVM

/// Real ext4 disks damaged on purpose, repaired with the bundled e2fsck. Needs build/resources.
@Suite(.serialized) struct DiskRepairTests {
    private let disks = DiskMigrationTests()
    private var tools: DiskMigration.Tools { DiskMigrationTests.tools }

    /// A folder with a journaled disk that holds a known payload.
    private func fixture() throws -> (root: URL, disk: URL, payload: Data) {
        let root = try disks.home(), disk = root.appendingPathComponent("data.img")
        let payload = try disks.populatedLegacy(at: disk, mib: 256)
        #expect(try DiskMigration.runTool(DiskMigrationTests.tools.tune2fs, ["-j", "-J", "size=16", disk.path]).status == 0)
        return (root, disk, payload)
    }

    private func write(_ bytes: [UInt8], at offset: UInt64, to disk: URL) throws {
        let file = try FileHandle(forUpdating: disk); defer { try? file.close() }
        try file.seek(toOffset: offset)
        try file.write(contentsOf: Data(bytes))
    }

    private func names(_ root: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() }

    @Test func aHealthyDiskIsLeftAlone() throws {
        let (root, disk, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let before = try disks.sha(disk)
        #expect(!DiskRepair.isDamaged(disk))
        #expect(try DiskRepair.repair(disk, tools: tools) == nil)
        #expect(try disks.sha(disk) == before && names(root) == ["data.img"])
    }

    @Test func recordedErrorsAreClearedAndTheOriginalGoesAfterAStart() throws {
        let (root, disk, payload) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try write([0x02, 0x00], at: 1024 + 0x3A, to: disk)   // EXT4_ERROR_FS
        let before = try disks.sha(disk)
        #expect(DiskRepair.isDamaged(disk))
        let report = try #require(try DiskRepair.repair(disk, tools: tools))
        #expect(!report.mayHaveLostData && !DiskRepair.isDamaged(disk))
        #expect(try disks.sha(report.original) == before)
        try disks.fsckClean(disk)
        #expect(try disks.contains(disk, payload))
        DiskRepair.removeOriginalsAfterStart(of: disk)
        #expect(try names(root) == ["data.img"])
    }

    @Test func aLostSuperblockComesBackFromItsBackup() throws {
        let (root, disk, payload) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try write([UInt8](repeating: 0, count: 1024), at: 1024, to: disk)
        #expect(DiskMigration.inspect(disk) == .notExt4 && DiskRepair.isDamaged(disk))
        _ = try #require(try DiskRepair.repair(disk, tools: tools))
        #expect(DiskMigration.inspect(disk) == .journaled)
        try disks.fsckClean(disk)
        #expect(try disks.contains(disk, payload))
    }

    @Test func heavyDamageKeepsTheOriginalUntilThePersonDeletesIt() throws {
        let (root, disk, payload) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try write([UInt8](repeating: 0xA5, count: 4096), at: 4096, to: disk)   // the group descriptors
        let before = try disks.sha(disk)
        let report = try #require(try DiskRepair.repair(disk, tools: tools))
        #expect(report.mayHaveLostData && DiskRepair.keptOriginals(of: disk) == [report.original])
        #expect(try disks.sha(report.original) == before)
        DiskRepair.removeOriginalsAfterStart(of: disk)
        #expect(DiskRepair.keptOriginals(of: disk) == [report.original])
        #expect(DiskMigration.inspect(disk) == .journaled)
        try disks.fsckClean(disk)
        #expect(try disks.contains(disk, payload))
    }

    /// `e2fsck -p` clears the names of lost files, calls it corrected and then finds the disk clean.
    @Test func filesDroppedByASafeRepairKeepTheOriginal() throws {
        let (root, disk, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let (table, size) = try inodeTable(disk)
        try write([UInt8](repeating: 0, count: size * 4), at: table + 11 * UInt64(size), to: disk)   // inodes 12 to 15: the files
        let before = try disks.sha(disk)
        let report = try #require(try DiskRepair.repair(disk, tools: tools))
        #expect(report.mayHaveLostData)
        DiskRepair.removeOriginalsAfterStart(of: disk)
        #expect(try disks.sha(report.original) == before)
    }

    @Test func aBrokenJournalKeepsTheOriginal() throws {
        let (root, disk, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let (table, size) = try inodeTable(disk)
        try write([UInt8](repeating: 0, count: size), at: table + 7 * UInt64(size), to: disk)   // inode 8, the journal
        let report = try #require(try DiskRepair.repair(disk, tools: tools))
        #expect(report.mayHaveLostData && DiskMigration.inspect(disk) == .journaled)
    }

    @Test func anEarlierOriginalStaysWhileADamagedOneIsKept() throws {
        let (root, disk, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try write([0x02, 0x00], at: 1024 + 0x3A, to: disk)
        let first = try #require(try DiskRepair.repair(disk, tools: tools))
        try write([UInt8](repeating: 0xA5, count: 4096), at: 4096, to: disk)
        let second = try #require(try DiskRepair.repair(disk, tools: tools))
        #expect(!first.mayHaveLostData && second.mayHaveLostData)
        DiskRepair.removeOriginalsAfterStart(of: disk)
        #expect(DiskRepair.keptOriginals(of: disk) == [first.original, second.original])
    }

    @Test func onlyKnownHarmlessWordsCountAsHarmless() {
        let disk = "/tmp/data.img.repairing"
        #expect(DiskRepair.isHarmless("\(disk): recovering journal\n\(disk): Clearing orphaned inode 14 (uid=0, gid=0, mode=0100644, size=9)\n\(disk): 312/65536 files (0.3% non-contiguous), 9000/65536 blocks", disk: disk))
        #expect(!DiskRepair.isHarmless("\(disk): Entry 'f110' in / (2) has deleted/unused inode 27.  CLEARED.", disk: disk))
        #expect(!DiskRepair.isHarmless("something new", disk: disk))
    }

    /// Byte offset of group 0's inode table, from its descriptor, and the size of one inode.
    private func inodeTable(_ disk: URL) throws -> (offset: UInt64, inodeSize: Int) {
        let file = try FileHandle(forReadingFrom: disk); defer { try? file.close() }
        try file.seek(toOffset: 4096 + 8)
        let b = [UInt8](try #require(try file.read(upToCount: 4)))
        let size = Int(try #require(Ext4Formatter.readSuperblock(at: disk)).inodeSize)
        return ((UInt64(b[0]) | UInt64(b[1]) << 8 | UInt64(b[2]) << 16 | UInt64(b[3]) << 24) * 4096, size)
    }

    @Test func aFailedRepairChangesNothing() throws {
        let (root, disk, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try write([0x02, 0x00], at: 1024 + 0x3A, to: disk)
        let before = try disks.sha(disk)
        #expect(throws: DiskMigration.Failure.self) { try DiskRepair.repair(disk, tools: .init(e2fsck: URL(fileURLWithPath: "/usr/bin/false"), tune2fs: tools.tune2fs)) }
        #expect(try disks.sha(disk) == before && names(root) == ["data.img"])
    }

    @Test func aFileThatIsNotADiskIsNotTouched() throws {
        let root = try disks.home(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("data.img")
        try Data("not a disk".utf8).write(to: file)
        #expect(!DiskRepair.isDamaged(file) && !DiskRepair.isDamaged(root.appendingPathComponent("missing")))
    }
}
