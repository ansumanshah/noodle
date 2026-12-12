import Foundation
import NoodleCore
import Testing

@Suite struct InstallLocationTests {
    @Test func diskImageAndTranslocationAreTemporary() {
        #expect(InstallLocation.isTemporary("/Volumes/Noodle 26.12.3/Noodle.app", readOnly: { _ in true }))
        // An app kept on a writable external drive is not temporary.
        #expect(!InstallLocation.isTemporary("/Volumes/External/Applications/Noodle.app", readOnly: { _ in false }))
        #expect(!InstallLocation.isOnReadOnlyVolume("/"))
        #expect(InstallLocation.isTemporary("/private/var/folders/x/T/AppTranslocation/ABC/d/Noodle.app"))
        #expect(!InstallLocation.isTemporary("/Applications/Noodle.app"))
        #expect(!InstallLocation.isTemporary("/Users/me/Applications/Noodle.app"))
    }
}

@Suite struct DiskSpaceTests {
    @Test func needsTheDownloadPlusHeadroom() {
        #expect(DiskSpace.hasRoom(for: 1_000, free: 1_200))
        #expect(!DiskSpace.hasRoom(for: 1_000, free: 1_199))
        #expect(DiskSpace.free(at: "/") ?? 0 > 0)
    }

    /// The plain statfs figure, the one `df` shows, not macOS's purgeable-space estimate (that query can hang).
    @Test func readsThePlainFreeFigureAtTheNearestFolder() throws {
        let home = NSTemporaryDirectory()
        let plain = try #require(try FileManager.default.attributesOfFileSystem(forPath: home)[.systemFreeSize] as? Int64)
        let free = try #require(DiskSpace.free(at: home + "noodle-missing-\(UUID().uuidString)/a"))
        #expect(abs(free - plain) < 512 << 20)
    }

    /// The status footer's free and total, from statfs like `df`, never the purgeable-space query.
    @Test func readsVolumeFreeAndTotal() throws {
        let home = NSTemporaryDirectory()
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: home)
        let total = try #require(attrs[.systemSize] as? Int64)
        let volume = try #require(DiskSpace.volume(at: home + "noodle-missing-\(UUID().uuidString)/a"))
        #expect(volume.total == total)
        #expect(volume.free > 0 && volume.free <= volume.total)
    }
}
