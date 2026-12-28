import Foundation
import Testing
@testable import NoodleCLI

/// The disk side of `noodle machine snapshot`, `restore` and `clone`, on real APFS clones in a temporary folder.
@Suite struct MachineSnapshotsTests {
    private struct Cut: Error {}

    private final class Fixture {
        let root = testFolder.appendingPathComponent("noodle-snap-\(UUID().uuidString)")
        let snapshots: MachineSnapshots
        var machine: URL { snapshots.machine }
        var folder: URL { machine.appendingPathComponent("snapshots") }

        init() throws {
            snapshots = MachineSnapshots(machine: root.appendingPathComponent("dev"))
            try FileManager.default.createDirectory(at: snapshots.machine, withIntermediateDirectories: true)
            try write("one")
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ text: String) throws { try Data(text.utf8).write(to: snapshots.disk) }
        func disk() throws -> String { try String(contentsOf: snapshots.disk, encoding: .utf8) }
        func saved(_ name: String) throws -> String { try String(contentsOf: snapshots.disk(of: name), encoding: .utf8) }
        func names() -> Set<String> { Set(snapshots.list().map(\.name)) }
        func hidden(_ url: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasPrefix(".") }
        }
        /// The current disk as a restore keeps it, before it is named `before-restore`.
        func stage(replaced text: String) throws {
            let replaced = folder.appendingPathComponent(".replaced")
            try FileManager.default.copyItem(at: folder.appendingPathComponent("before-restore"), to: replaced)
            try Data(text.utf8).write(to: replaced.appendingPathComponent("disk.img"))
        }
        /// The same machine with a clone step that fails on its `number`th call.
        func failing(onClone number: Int) -> MachineSnapshots {
            var count = 0
            return MachineSnapshots(machine: machine, clone: { source, target in
                count += 1
                if count == number { throw Cut() }
                try MachineSnapshots.cloneFile(source, to: target)
            })
        }
    }

    private func config(_ name: String) -> MachineConfig {
        MachineConfig(name: name, distro: "alpine", image: "alpine", cpus: 2, memoryMiB: 512, diskGiB: 20, user: "me", uid: 501, ready: true).clone(named: name)
    }

    @Test func takeListAndDelete() throws {
        let f = try Fixture()
        #expect(f.snapshots.nextName() == "snapshot-1")
        try f.snapshots.take("snapshot-1")
        try f.write("two")
        try f.snapshots.take("later")
        #expect(f.snapshots.list().map(\.name) == ["later", "snapshot-1"])
        #expect(f.snapshots.nextName() == "snapshot-2")
        #expect(try f.saved("snapshot-1") == "one")
        #expect(throws: CLIError.self) { try f.snapshots.take("later") }
        #expect(throws: CLIError.self) { try f.snapshots.take("before-restore") }
        #expect(throws: CLIError.self) { try f.snapshots.take("../up") }
        try f.snapshots.delete("later")
        #expect(f.names() == ["snapshot-1"])
        try f.snapshots.delete("snapshot-1")
        #expect(!FileManager.default.fileExists(atPath: f.folder.path))
        #expect(throws: CLIError.self) { try f.snapshots.delete("snapshot-1") }
        #expect(try f.disk() == "two")
    }

    @Test func aRestoreCanBeTakenBack() throws {
        let f = try Fixture()
        try f.snapshots.take("base")
        try f.write("two")
        try f.snapshots.restore("base")
        #expect(try f.disk() == "one")
        #expect(try f.saved("before-restore") == "two")
        try f.snapshots.restore("before-restore")
        #expect(try f.disk() == "two")
        #expect(try f.saved("before-restore") == "one")
        #expect(f.names() == ["base", "before-restore"])
        #expect(!f.snapshots.hasLeftovers)
    }

    @Test(arguments: [1, 2]) func aFailedRestoreChangesNothing(clone: Int) throws {
        let f = try Fixture()
        try f.snapshots.take("base")
        try f.write("two")
        try f.snapshots.restore("base")
        try f.write("three")
        #expect(throws: Cut.self) { try f.failing(onClone: clone).restore("base") }
        #expect(try f.disk() == "three")
        #expect(try f.saved("before-restore") == "two")
        #expect(!f.snapshots.hasLeftovers)
    }

    @Test func aFailedSnapshotLeavesNothing() throws {
        let f = try Fixture()
        #expect(throws: Cut.self) { try f.failing(onClone: 1).take("base") }
        #expect(f.snapshots.list().isEmpty)
        #expect(!f.snapshots.hasLeftovers)
    }

    /// A crash before the disk was swapped is undone. After the swap the replaced disk only lacks its name, and gets it.
    @Test(arguments: [false, true]) func aRestoreCutShortIsUndoneOrFinished(swapped: Bool) throws {
        let f = try Fixture()
        try f.snapshots.take("base")
        try f.write("two")
        try f.snapshots.restore("base")
        try f.stage(replaced: "current")
        if !swapped { try Data("new".utf8).write(to: f.machine.appendingPathComponent(".restore.img")) }
        #expect(f.snapshots.hasLeftovers)
        try f.snapshots.recover()
        #expect(try f.disk() == "one")
        #expect(try f.saved("before-restore") == (swapped ? "current" : "two"))
        #expect(f.names() == ["base", "before-restore"])
        #expect(!f.snapshots.hasLeftovers)
    }

    @Test func theNextSnapshotFreesWhatACrashLeft() throws {
        let f = try Fixture()
        for name in [".draft", ".deleted-1"] {
            try FileManager.default.createDirectory(at: f.folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: f.folder.appendingPathComponent(name).appendingPathComponent("disk.img"))
        }
        #expect(f.snapshots.list().isEmpty)
        try f.snapshots.take("base")
        #expect(try f.saved("base") == "one")
        #expect(try f.hidden(f.folder).isEmpty)
    }

    @Test func otherFileSystemsAreRefused() throws {
        let f = try Fixture()
        try f.snapshots.take("base")
        let other = MachineSnapshots(machine: f.machine, fileSystem: { _ in "exfat" })
        let refused: [() throws -> Void] = [
            { try other.take("more") }, { try other.restore("base") }, { try other.cloneMachine(as: config("test"), from: nil) },
        ]
        for work in refused {
            let error = #expect(throws: CLIError.self) { try work() }
            #expect(error?.description.contains("exfat") == true)
        }
        #expect(f.names() == ["base"])
        #expect(try f.disk() == "one")
    }

    @Test func aCloneIsAnotherMachineWithoutSnapshots() throws {
        let f = try Fixture()
        try f.snapshots.take("base")
        try f.write("two")
        let stale = f.root.appendingPathComponent(".clone-old")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try f.snapshots.cloneMachine(as: config("test"), from: nil)
        try f.snapshots.cloneMachine(as: config("older"), from: "base")
        let test = MachineSnapshots(machine: f.root.appendingPathComponent("test"))
        #expect(try String(contentsOf: test.disk, encoding: .utf8) == "two")
        #expect(try String(contentsOf: f.root.appendingPathComponent("older/disk.img"), encoding: .utf8) == "one")
        #expect(test.list().isEmpty)
        let saved = try JSONDecoder().decode(MachineConfig.self, from: Data(contentsOf: test.machine.appendingPathComponent("machine.json")))
        #expect(saved.name == "test" && saved.setup == .needsIdentity)
        #expect(try f.hidden(f.root).isEmpty)
    }

    @Test func aFailedCloneLeavesNoMachine() throws {
        let f = try Fixture()
        #expect(throws: Cut.self) { try f.failing(onClone: 1).cloneMachine(as: config("test"), from: nil) }
        #expect(throws: CLIError.self) { try f.snapshots.cloneMachine(as: config("dev"), from: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["dev"])
        #expect(try f.disk() == "one")
    }

    @Test func aNearlyFullDiskIsRefusedWithBothNumbers() throws {
        var snapshots = try Fixture().snapshots
        snapshots.freeSpace = { _ in 900_000_000 }
        let error = #expect(throws: CLIError.self) { try snapshots.requireRoom() }
        #expect(error?.localizedDescription.contains(fmtBytes(900_000_000)) == true)
        #expect(error?.localizedDescription.contains(fmtBytes(UInt64(MachineSnapshots.leastFree))) == true)
        snapshots.freeSpace = { _ in MachineSnapshots.leastFree }
        try snapshots.requireRoom()
        snapshots.freeSpace = { _ in nil }   // no answer is no reason to refuse
        try snapshots.requireRoom()
    }

    @Test func nothingIsMadeOnANearlyFullDisk() throws {
        let f = try Fixture()
        var snapshots = f.snapshots
        snapshots.freeSpace = { _ in 900_000_000 }
        #expect(throws: CLIError.self) { try snapshots.take("one") }
        #expect(throws: CLIError.self) { try snapshots.cloneMachine(as: config("test"), from: nil) }
        #expect(f.names().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["dev"])
    }

    @Test func argumentsAreNamesOneOptionAndYes() {
        let delete = MachineArguments(["dev", "--delete", "base", "--yes"], names: 1...2, option: "--delete")
        #expect(delete?.names == ["dev"] && delete?.value == "base")
        #expect(MachineArguments(["dev", "test", "-y"], names: 2...2)?.names == ["dev", "test"])
        #expect(MachineArguments(["dev"], names: 2...2) == nil)
        #expect(MachineArguments(["dev", "--delete"], names: 1...2, option: "--delete") == nil)
        #expect(MachineArguments(["dev", "--json"], names: 1...2) == nil)
    }
}
