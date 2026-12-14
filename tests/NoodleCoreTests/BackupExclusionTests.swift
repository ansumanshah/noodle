import Foundation
import Testing
import NoodleCore

@Suite struct BackupExclusionTests {
    @Test func existingMachineAndDataDisksAreExcludedFromBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let disks = ["data.img", "machines/dev/disk.img"].map { root.appendingPathComponent($0) }
        for disk in disks {
            try FileManager.default.createDirectory(at: disk.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: disk)
        }
        BackupExclusion.excludeExistingDisks(NoodlePaths(root: root))
        for disk in disks {
            let fresh = URL(fileURLWithPath: disk.path)
            #expect(try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
    }
}
