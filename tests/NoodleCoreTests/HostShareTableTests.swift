import Testing
@testable import NoodleCore

@Suite struct HostShareTableTests {
    private func table() -> HostShareTable {
        var t = HostShareTable()
        t.add(["ka": .init(path: "/a", readOnly: false, inode: 1), "kb": .init(path: "/b", readOnly: true, inode: 2)])
        return t
    }

    @Test func liveFoldersResolveToThemselves() {
        var t = table()
        #expect(t.resolve(placeholder: "/empty") { $0 == "/a" ? 1 : 2 } == table().entries)
    }

    @Test func aMissingFolderKeepsItsKeyAndModeOnThePlaceholder() {
        var t = table()
        let live = t.resolve(placeholder: "/empty") { $0 == "/a" ? 1 : nil }
        #expect(live["ka"]?.path == "/a")
        #expect(live["kb"] == .init(path: "/empty", readOnly: true, inode: 2))
    }

    @Test func aFolderRecreatedAtTheSamePathStaysOnThePlaceholder() {
        var t = table()
        #expect(t.resolve(placeholder: "/empty") { $0 == "/a" ? 99 : 2 }["ka"]?.path == "/empty")
    }

    @Test func aFolderMovedAwayAndBackGetsANewKey() {
        var t = HostShareTable()
        let first = t.key(for: "/a", inode: 1, readOnly: false)
        #expect(first == HostShareKey.key(directory: "/a", inode: 1, readOnly: false))
        t.add([first: .init(path: "/a", readOnly: false, inode: 1)])
        _ = t.resolve(placeholder: "/empty") { _ in 99 }           // moved away: another folder sits at /a
        #expect(t.resolve(placeholder: "/empty") { _ in 1 }[first]?.path == "/empty")   // moved back: key stays retired
        let second = t.key(for: "/a", inode: 1, readOnly: false)
        #expect(second != first)
        t.add([second: .init(path: "/a", readOnly: false, inode: 1)])
        #expect(t.resolve(placeholder: "/empty") { _ in 1 }[second]?.path == "/a")
    }

    @Test func aStoppedVMForgetsRetiredKeys() {
        var t = table()
        _ = t.resolve(placeholder: "/empty") { _ in nil }
        t.removeAll()
        #expect(t.key(for: "/a", inode: 1, readOnly: false) == HostShareKey.key(directory: "/a", inode: 1, readOnly: false))
    }

    @Test func addingNeverReplacesARetainedKey() {
        var t = table()
        t.add(["ka": .init(path: "/other", readOnly: true, inode: 3)])
        #expect(t.entries["ka"] == .init(path: "/a", readOnly: false, inode: 1))
    }
}
