import Foundation
import Testing
@testable import NoodleCore

@Suite struct StorageUsageTests {
    @Test func stoppedContainersAndTheImagesOnlyTheyUseCountAsUnused() {
        // a: nothing uses it. b: has a digest (not dangling). c: only a stopped container uses it. d: a running one does.
        let images: [StorageUsage.Image] = [.init(id: "a", dangling: true, size: 100), .init(id: "b", dangling: false, size: 200),
                                            .init(id: "c", dangling: true, size: 300), .init(id: "d", dangling: true, size: 400)]
        let containers: [StorageUsage.Container] = [.init(running: false, imageID: "c", size: 10), .init(running: true, imageID: "d", size: 5)]
        let folder = StorageUsage.Folder(total: 5000, engine: 2000, models: 900)
        let u = StorageUsage.split(folder: folder, layers: 1000, images: images, containers: containers, volumes: 50)
        #expect(u.untaggedImages == 2 && u.stoppedContainers == 1)
        #expect(u.reclaimable == 410)
        #expect(u.bytes(.images) == 600 && u.bytes(.containers) == 5 && u.bytes(.volumes) == 50)
        #expect(u.bytes(.models) == 900 && u.bytes(.unused) == 410)
        #expect(u.bytes(.other) == 5000 - 600 - 5 - 50 - 900 - 410)
        #expect(u.total == 5000)
        #expect(u.segments.map(\.kind) == StorageUsage.Kind.allCases)
    }

    @Test func dockerSizesNeverAddUpToMoreThanTheDiskThatHoldsThem() {
        // Unpacked layers report 10 GB but data.img holds 2 GB on the Mac: the parts share those 2 GB.
        let images: [StorageUsage.Image] = [.init(id: "x", dangling: true, size: 2_000)]
        let folder = StorageUsage.Folder(total: 3_000, engine: 2_000, models: 500)
        let u = StorageUsage.split(folder: folder, layers: 10_000, images: images,
                                   containers: [.init(running: true, imageID: "y", size: 6_000)], volumes: 2_000)
        let parts = u.segments.reduce(0) { $0 + $1.bytes }
        #expect(parts == u.total && u.total == 3_000)
        #expect(u.segments.filter { [.images, .containers, .volumes, .unused].contains($0.kind) }.reduce(0) { $0 + $1.bytes } <= 2_000)
        #expect(u.bytes(.models) == 500 && u.bytes(.other) >= 500)
        #expect(u.reclaimable == u.bytes(.unused))
    }

    @Test func noticeShowsOnlyAboveTwoGigabytes() {
        var u = StorageUsage()
        u.reclaimable = StorageUsage.noticeBytes
        #expect(!u.showsNotice)
        u.reclaimable += 1
        #expect(u.showsNotice)
    }

    @Test func hardLinkedFilesCountOnceWhenAsked() throws {
        let dir = testFolder.appendingPathComponent("noodle-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = dir.appendingPathComponent("a")
        try Data(repeating: 1, count: 100_000).write(to: first)
        let one = StorageUsage.allocatedBytes(of: dir, linkedOnce: true)
        try FileManager.default.linkItem(at: first, to: dir.appendingPathComponent("b"))
        #expect(StorageUsage.allocatedBytes(of: dir, linkedOnce: true) == one)
        #expect(StorageUsage.allocatedBytes(of: dir) == one * 2)
    }

    @Test func allocatedBytesCountsWhatTheFolderHolds() throws {
        let dir = testFolder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data(count: 100_000).write(to: dir.appendingPathComponent("sub/a"))
        #expect(StorageUsage.allocatedBytes(of: dir) >= 100_000)
        #expect(StorageUsage.allocatedByTopLevel(of: dir)["sub"] == StorageUsage.allocatedBytes(of: dir))
        #expect(StorageUsage.allocatedBytes(of: dir.appendingPathComponent("missing")) == 0)
    }
}
