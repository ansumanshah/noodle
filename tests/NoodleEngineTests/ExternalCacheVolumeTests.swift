import Foundation
import Testing
@testable import NoodleCLI

/// A model cache linked onto another volume must be skipped without touching it (touching it triggers the macOS prompt).
@Suite struct ExternalCacheVolumeTests {
    @Test func symlinkIntoVolumesIsSkipped() throws {
        let dir = try scratchDir("vol")
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("hub").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/Volumes/NoSuchDrive/hf-cache")
        #expect(ModelStore.onOtherVolume(link))
        #expect(ModelStore.onOtherVolume(link + "/models--x"))
        #expect(!ModelStore.onOtherVolume(dir.path))
        #expect(ModelStore.huggingFaceRoot(["HF_HUB_CACHE": link]) == nil)
    }
}
