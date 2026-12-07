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
}
