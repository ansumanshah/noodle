import Foundation
import OSLog
import NoodleCore

extension VMController {
    /// Checks a disk that is damaged, or whose guest powered off before it was ready, and repairs a copy of it.
    /// Returns whether a repaired disk took its place. Runs off the actor: a check can take seconds.
    static func repairDataDisk(_ url: URL) async throws -> Bool {
        let tools = DiskMigration.Tools(resources: try resourcesDirectory())
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Bool, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(with: Result {
                    guard let report = try DiskRepair.repair(url, tools: tools) else { return false }
                    let kept = report.mayHaveLostData ? "some data may be lost, so the damaged original is kept" : "the original is kept until the next start"
                    note("repaired the Linux disk \(url.path); \(kept) at \(report.original.path)")
                    return true
                })
            }
        }
    }

    static func note(_ message: String) {
        Logger(subsystem: "app.noodle", category: "vm").notice("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("noodled: \(message)\n".utf8))
    }

    private static func resourcesDirectory() throws -> URL {
        if let value = ProcessInfo.processInfo.environment["NOODLE_RESOURCES"], !value.isEmpty {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        guard let bundled = Bundle.main.resourceURL else {
            throw VMError.invalidConfiguration("Noodle's disk tools are unavailable; set NOODLE_RESOURCES or reinstall Noodle")
        }
        return bundled
    }

    static func prepareDataDisk(_ url: URL, sizeBytes: UInt64) throws {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard let superblock = Ext4Formatter.readSuperblock(at: url) else {
                throw VMError.invalidConfiguration("data disk at \(url.path) is not a readable ext4 image; preserve it and restore or repair it before starting Noodle")
            }
            guard superblock.compat & 0x4 != 0 else {
                throw VMError.invalidConfiguration("data disk at \(url.path) has no journal and cannot be safely started. It was not modified. Stop Noodle, then run `\(DiskMigration.command(forDisk: url))` to make a verified journaled copy (it keeps your original as \(DiskMigration.backupName))")
            }
            try Ext4Formatter.syncParentDirectory(of: url)
        } else if errno == ENOENT {
            let resources = try resourcesDirectory()
            try Ext4Formatter.formatJournaled(at: url, sizeBytes: sizeBytes, tool: resources.appendingPathComponent("mke2fs"),
                                              config: resources.appendingPathComponent("mke2fs.conf"))
        } else {
            throw VMError.invalidConfiguration("cannot inspect data disk at \(url.path): \(String(cString: strerror(errno)))")
        }
        BackupExclusion.exclude(url)
    }
}
