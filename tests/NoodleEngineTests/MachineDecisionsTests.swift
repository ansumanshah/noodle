import Foundation
import Testing
@testable import NoodleCLI

/// What `noodle machine` decides before it touches a VM or a disk.
@Suite struct MachineDecisionsTests {
    private let source = MachineConfig(name: "dev", distro: "ubuntu", image: "ubuntu", cpus: 2, memoryMiB: 512, diskGiB: 20,
                                       user: "me", uid: 501, share: "/tmp/work", systemd: true, ready: true)

    /// A first start cut short leaves the VM up with the source's identity, so a running clone is not "already running".
    @Test func aRunningCloneWithoutItsIdentityIsStoppedFirst() {
        #expect(machineStartStep(.needsIdentity, seeded: false, running: true) == .giveIdentity(stopFirst: true))
        #expect(machineStartStep(.needsIdentity, seeded: false, running: false) == .giveIdentity(stopFirst: false))
    }

    @Test func otherMachinesStartAsBefore() {
        #expect(machineStartStep(.complete, seeded: false, running: true) == .alreadyRunning)
        #expect(machineStartStep(.complete, seeded: false, running: false) == .boot)
        #expect(machineStartStep(.incomplete, seeded: true, running: false) == .boot)
        #expect(machineStartStep(.incomplete, seeded: false, running: false) == .refuse)
    }

    /// An older noodle reads only `ready`, and refuses a machine where it is false.
    @Test func aCloneIsNotReadyAndNotIncomplete() {
        let clone = source.clone(named: "test")
        #expect(clone.name == "test" && !clone.ready && clone.setup == .needsIdentity)
        #expect(clone.share == source.share && clone.systemd == true)
        #expect(source.setup == .complete)
        var unfinished = source
        unfinished.ready = false
        #expect(unfinished.setup == .incomplete)
    }

    @Test func oneQuestionCoversTheStopAndTheLostDisk() throws {
        let kept = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(machineOffQuestion("dev", running: false, deletesDiskOf: nil) == nil)
        let stop = try #require(machineOffQuestion("dev", running: true, deletesDiskOf: nil))
        #expect(stop.question == "dev will stop and start again. Continue?")
        let loss = try #require(machineOffQuestion("dev", running: false, deletesDiskOf: kept))
        #expect(loss.without.hasPrefix("This deletes before-restore, the disk kept on ") && !loss.without.contains("running"))
        let both = try #require(machineOffQuestion("dev", running: true, deletesDiskOf: kept))
        #expect(both.question.hasPrefix("This deletes before-restore, the disk kept on "))
        #expect(both.question.hasSuffix(" dev will stop and start again. Continue?"))
    }

    @Test func onlyAnotherSnapshotDeletesTheKeptDisk() throws {
        let machine = testFolder.appendingPathComponent("noodle-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: machine) }
        try FileManager.default.createDirectory(at: machine, withIntermediateDirectories: true)
        let snapshots = MachineSnapshots(machine: machine)
        try Data("one".utf8).write(to: snapshots.disk)
        try snapshots.take("base")
        #expect(snapshots.keptDiskLost(restoring: "base") == nil)
        try snapshots.restore("base")
        #expect(snapshots.keptDiskLost(restoring: "base") != nil)
        #expect(snapshots.keptDiskLost(restoring: "before-restore") == nil)
    }
}
