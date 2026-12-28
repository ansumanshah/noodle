import Foundation
import Testing
@testable import NoodleCore

private func folder(_ inode: UInt64, on volume: UUID? = nil) -> HostShareKey.FolderID { .init(volume: volume, inode: inode) }

@Suite struct HostShareTableTests {
    private func table() -> HostShareTable {
        var t = HostShareTable()
        t.add(["ka": .init(path: "/a", readOnly: false, id: folder(1)), "kb": .init(path: "/b", readOnly: true, id: folder(2))])
        return t
    }

    @Test func liveFoldersResolveToThemselves() {
        var t = table()
        #expect(t.resolve(placeholders: "/empty") { $0 == "/a" ? folder(1) : folder(2) } == table().entries)
    }

    @Test func aMissingFolderKeepsItsKeyAndModeOnThePlaceholder() {
        var t = table()
        let live = t.resolve(placeholders: "/empty") { $0 == "/a" ? folder(1) : nil }
        #expect(live["ka"]?.path == "/a")
        #expect(live["kb"] == .init(path: "/empty/kb", readOnly: true, id: folder(2)))
    }

    @Test func aFolderRecreatedAtTheSamePathStaysOnThePlaceholder() {
        var t = table()
        #expect(t.resolve(placeholders: "/empty") { $0 == "/a" ? folder(99) : folder(2) }["ka"]?.path == "/empty/ka")
    }

    @Test func aFolderMovedAwayAndBackGetsANewKey() {
        var t = HostShareTable()
        let first = t.key(for: "/a", id: folder(1), readOnly: false)
        #expect(first == HostShareKey.key(directory: "/a", id: folder(1), readOnly: false))
        t.add([first: .init(path: "/a", readOnly: false, id: folder(1))])
        _ = t.resolve(placeholders: "/empty") { _ in folder(99) }           // moved away: another folder sits at /a
        #expect(t.resolve(placeholders: "/empty") { _ in folder(1) }[first]?.path == "/empty/\(first)")   // moved back: key stays retired
        let second = t.key(for: "/a", id: folder(1), readOnly: false)
        #expect(second != first)
        t.add([second: .init(path: "/a", readOnly: false, id: folder(1))])
        #expect(t.resolve(placeholders: "/empty") { _ in folder(1) }[second]?.path == "/a")
    }

    /// A bind mount follows its folder: swapping the share under a running container would lose the files for good.
    @Test func aFolderMovedWhileAContainerUsesItKeepsItsKey() {
        let entry = HostShareTable.Entry(path: "/a", readOnly: false, id: folder(1), fileID: "/.vol/5/1")
        var t = HostShareTable()
        t.add(["ka": entry])
        let moved: (String) -> HostShareKey.FolderID? = { $0 == "/.vol/5/1" ? folder(1) : folder(99) }             // another folder sits at /a
        #expect(t.resolve(placeholders: "/empty", inUse: ["ka"], idOf: moved)["ka"] == entry)
        #expect(entry.sharedPath == "/.vol/5/1")
        #expect(t.resolve(placeholders: "/empty", inUse: [], idOf: moved)["ka"]?.sharedPath == "/empty/ka")   // the container stopped
    }

    @Test func aDeletedFolderIsRetiredEvenInUse() {
        var t = HostShareTable()
        t.add(["ka": .init(path: "/a", readOnly: false, id: folder(1), fileID: "/.vol/5/1")])
        #expect(t.resolve(placeholders: "/empty", inUse: ["ka"]) { $0 == "/a" ? folder(99) : nil }["ka"]?.sharedPath == "/empty/ka")
    }

    /// A disk plugged in later can bring the same path, inode and device number as the one that was removed.
    @Test func theSameInodeOnAnotherDiskIsAnotherFolder() {
        let first = folder(2, on: UUID()), second = folder(2, on: UUID())
        var t = HostShareTable()
        let key = t.key(for: "/Volumes/X", id: first, readOnly: false)
        #expect(key != t.key(for: "/Volumes/X", id: second, readOnly: false))
        t.add([key: .init(path: "/Volumes/X", readOnly: false, id: first, fileID: "/.vol/5/2")])
        #expect(t.resolve(placeholders: "/empty", inUse: [key]) { _ in second }[key]?.sharedPath == "/empty/\(key)")
    }

    @Test func aFileIDPathFollowsAMove() throws {
        let root = testFolder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        let folder = try #require(HostShareKey.id(of: a.path))
        #expect(folder.volume != nil)
        let id = try #require(HostShareKey.fileIDPath(of: a.path))
        try FileManager.default.moveItem(at: a, to: b)
        #expect(HostShareKey.id(of: id) == folder)
        try FileManager.default.removeItem(at: b)
        #expect(HostShareKey.id(of: id) == nil)
        #expect(HostShareKey.fileIDPath(of: a.path) == nil)
    }

    @Test func aFolderOnARemovedDiskGetsANewKeyWhenTheDiskIsBack() {
        var t = table()
        t.add(["kc": .init(path: "/c", readOnly: false, id: folder(3), device: 7)])
        t.retire(disks: [7])
        let live = t.resolve(placeholders: "/empty") { $0 == "/c" ? folder(3) : $0 == "/a" ? folder(1) : folder(2) }
        #expect(live["kc"]?.path == "/empty/kc")
        #expect(live["ka"]?.path == "/a")
    }

    @Test func aStoppedVMForgetsRetiredKeys() {
        var t = table()
        _ = t.resolve(placeholders: "/empty") { _ in nil }
        t.removeAll()
        #expect(t.key(for: "/a", id: folder(1), readOnly: false) == HostShareKey.key(directory: "/a", id: folder(1), readOnly: false))
    }

    @Test func addingNeverReplacesARetainedKey() {
        var t = table()
        t.add(["ka": .init(path: "/other", readOnly: true, id: folder(3))])
        #expect(t.entries["ka"] == .init(path: "/a", readOnly: false, id: folder(1)))
    }

    /// One folder under several names crashes the VM process (see `HostShareTable`).
    @Test func noTwoKeysShareAPlaceholder() {
        var t = table()
        #expect(Set(t.resolve(placeholders: "/empty") { _ in nil }.values.map(\.path)).count == 2)
    }
}
