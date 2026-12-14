import Darwin
import Foundation
import Testing
@testable import NoodleApp

@MainActor @Suite struct MacMachineTests {
    private let profile = MacMachineProfile(osVersion: "26.0", osBuild: "fixture", cpus: 4,
                                            memory: 4 * MacMachineFiles.gib,
                                            hardwareModel: Data([1]), machineIdentifier: Data([2]))

    @Test func diskIsSparseAndCreationPreservesExistingData() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try MacMachineFiles.stage(in: home)
        try files.createDisk()
        let attributes = try files.disk.resourceValues(forKeys: [.fileSizeKey, .fileAllocatedSizeKey])
        #expect(attributes.fileSize == Int(MacMachineFiles.diskSize))
        #expect(try #require(attributes.fileAllocatedSize) < 1_048_576)
        #expect(throws: POSIXError.self) { try files.createDisk() }
    }

    @Test func publishCannotReplaceAnExistingGuest() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installed = try MacMachineFiles.stage(in: home)
        let incoming = try MacMachineFiles.stage(in: home)
        let destination = MacMachineFiles(directory: home.appendingPathComponent(MacMachineFiles.folderName, isDirectory: true))
        try installed.publish(to: destination)
        #expect(throws: MacMachineError.destinationExists) { try incoming.publish(to: destination) }
        #expect(FileManager.default.fileExists(atPath: incoming.directory.path))
        #expect(FileManager.default.fileExists(atPath: destination.directory.path))
    }

    @Test func runningMachineLockPreventsAnotherStart() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try MacMachineFiles.stage(in: home)
        let lock = try files.lock()
        #expect(throws: MacMachineError.inUse) { try files.lock() }
        try lock.close()
        // A child another test is spawning can hold a copy of the descriptor until it execs.
        var again = try? files.lock()
        for _ in 0..<50 where again == nil { usleep(100_000); again = try? files.lock() }
        try #require(again).close()
    }

    @Test func selectionSurvivesRelaunchAndMissingStorageCanBeReconnected() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try MacMachineFiles.stage(in: home)
        let first = MacMachineStore(home: home)
        first.openExisting(files.directory)
        #expect(first.profile == nil)
        try Data().write(to: files.auxiliaryStorage)
        try files.createDisk()
        try files.save(profile)
        first.openExisting(files.directory)
        #expect(first.profile == profile)

        let reopened = MacMachineStore(home: home)
        reopened.setWindowVisible(true)
        #expect(reopened.files == files && reopened.profile == nil && reopened.statusText == "Saved")
        reopened.reload()
        #expect(reopened.profile == profile && reopened.files == files)
        let moved = home.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: files.directory, to: moved)
        reopened.reload()
        #expect(reopened.profile == nil && reopened.error != nil)
        reopened.openExisting(moved)
        #expect(reopened.profile == profile && reopened.error == nil)
    }

    @Test func selectionRejectsLinkedStorage() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try MacMachineFiles.stage(in: home)
        try files.save(profile)
        let outside = home.appendingPathComponent("host-file")
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: files.disk, withDestinationURL: outside)
        try Data().write(to: files.auxiliaryStorage)
        #expect(throws: MacMachineError.incompleteMachine) { try files.load() }
    }

    @Test func diskOwnershipMatchesAnOpenDescriptor() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try MacMachineFiles.stage(in: home)
        try files.createDisk()
        try Data().write(to: files.auxiliaryStorage)
        let disk = try FileHandle(forReadingFrom: files.disk)
        #expect(MacMachineUsageSampler.holdsDisk(files.disk, pid: getpid()))
        #expect(!MacMachineUsageSampler.holdsDisk(files.auxiliaryStorage, pid: getpid()))
        try disk.close()
        #expect(!MacMachineUsageSampler.holdsDisk(files.disk, pid: getpid()))
    }

    @Test func cpuFractionUsesHostCoresAndRejectsAReusedProcess() {
        let first = MacMachineProcessReading(processStart: 1, sampledAt: 1_000, cpuNanos: 500, physicalBytes: 1)
        let second = MacMachineProcessReading(processStart: 1, sampledAt: 2_000, cpuNanos: 2_000, physicalBytes: 2)
        let reused = MacMachineProcessReading(processStart: 2, sampledAt: 3_000, cpuNanos: 3_000, physicalBytes: 3)
        #expect(second.coreFraction(since: first) == 1.5)
        #expect(reused.coreFraction(since: second) == nil)
        #expect(first.coreFraction(since: second) == nil)
    }

    private func machine(in home: URL) throws -> MacMachineFiles {
        let files = try MacMachineFiles.stage(in: home)
        try Data("disk v1".utf8).write(to: files.disk)
        try Data("aux v1".utf8).write(to: files.auxiliaryStorage)
        try files.save(profile)
        return files
    }

    private func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    @Test func snapshotNamesDoNotRepeatAndOnlyTheLastAutomaticOneIsKept() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        let first = try files.commitSnapshot(files.draftSnapshot())
        let second = try files.commitSnapshot(files.draftSnapshot())
        #expect([first.name, second.name] == ["Snapshot 1", "Snapshot 2"] && !first.hasState)
        try files.delete(first.id)
        #expect(try files.commitSnapshot(files.draftSnapshot()).name == "Snapshot 3")
        try files.commitSnapshot(files.draftSnapshot(), automatic: true)
        let latest = try files.commitSnapshot(files.draftSnapshot(), automatic: true)
        #expect(files.snapshots().filter(\.automatic).map(\.id) == [latest.id])
        #expect(latest.name == "Before last run" && files.snapshots().count == 3)
    }

    @Test func restoreRollsBackTheDiskAndTheSavedState() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        let off = try files.commitSnapshot(files.draftSnapshot())
        let draft = try files.draftSnapshot()
        try Data("state v1".utf8).write(to: draft.appendingPathComponent(files.savedState.lastPathComponent))
        let running = try files.commitSnapshot(draft)
        #expect(running.hasState)
        try Data("disk v2".utf8).write(to: files.disk)
        try files.restore(running.id)
        #expect(try text(files.disk) == "disk v1" && text(files.savedState) == "state v1")
        try files.restore(off.id)
        #expect(!FileManager.default.fileExists(atPath: files.savedState.path))
    }

    @Test func aRestoreThatFailsHalfwayLeavesTheMachineAsItWas() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        let snapshot = try files.commitSnapshot(files.draftSnapshot())
        try Data("disk v2".utf8).write(to: files.disk)
        try Data("aux v2".utf8).write(to: files.auxiliaryStorage)
        try Data("state v2".utf8).write(to: files.savedState)
        var cloned = 0
        #expect(throws: POSIXError.self) {
            try files.restore(snapshot.id, clone: { source, target in
                cloned += 1
                if cloned == 2 { throw POSIXError(.ENOSPC) }
                try MacMachineFiles.clone(source, to: target)
            })
        }
        #expect(try text(files.disk) == "disk v2" && text(files.auxiliaryStorage) == "aux v2" && text(files.savedState) == "state v2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.directory.path).filter { $0.hasPrefix(".restore") } == [])
    }

    @Test func aRestoreCutShortAfterCommittingIsFinishedOnTheNextOpen() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        try Data("state v2".utf8).write(to: files.savedState)
        // What a crash leaves after the commit: the disk already moved, the rest still waiting.
        let ready = files.directory.appendingPathComponent(".restore-ready", isDirectory: true)
        try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: false)
        try Data("aux old".utf8).write(to: ready.appendingPathComponent("AuxiliaryStorage"))
        try Data().write(to: ready.appendingPathComponent("NoState"))
        _ = try files.load()
        #expect(try text(files.auxiliaryStorage) == "aux old")
        #expect(!FileManager.default.fileExists(atPath: files.savedState.path) && !FileManager.default.fileExists(atPath: ready.path))
    }

    @Test func snapshotRestoreAndDuplicateRefuseAVolumeWithoutClones() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        let snapshot = try files.commitSnapshot(files.draftSnapshot())
        let exFAT: (URL) -> String = { _ in "exfat" }
        #expect(throws: MacMachineError.needsAPFS("exfat")) { try files.draftSnapshot(type: exFAT) }
        #expect(throws: MacMachineError.needsAPFS("exfat")) { try files.restore(snapshot.id, type: exFAT) }
        #expect(throws: MacMachineError.needsAPFS("exfat")) { try files.duplicate(identifier: Data(), macAddress: "", type: exFAT) }
        #expect(MacMachineError.needsAPFS("exfat").errorDescription?.contains("EXFAT") == true)
        #expect(MacMachineFiles.volumeType(of: home) == "apfs")
    }

    @Test func duplicateSharesTheDiskButNotTheIdentityOrSavedState() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        try Data("state".utf8).write(to: files.savedState)
        let copy = try files.duplicate(identifier: Data([9]), macAddress: "02:00:00:00:00:01")
        #expect(copy.directory.lastPathComponent == "Noodle Mac 2.noodlemac")
        #expect(try copy.load().machineIdentifier == Data([9]) && text(copy.disk) == "disk v1")
        #expect(!FileManager.default.fileExists(atPath: copy.savedState.path))
        #expect(try files.duplicate(identifier: Data([8]), macAddress: "").directory.lastPathComponent == "Noodle Mac 3.noodlemac")
    }

    @Test func sizesSeparateSharedFromUniqueBlocks() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        try Data(repeating: 7, count: 4 << 20).write(to: files.disk)
        let snapshot = try files.commitSnapshot(files.draftSnapshot())
        #expect(files.uniqueBytes(of: snapshot.id) < 1 << 20)
        try Data(repeating: 8, count: 4 << 20).write(to: files.disk)
        #expect(files.uniqueBytes(of: snapshot.id) >= 4 << 20)
        #expect(files.allocatedBytes >= 4 << 20)
    }

    @Test func disksSnapshotsAndCopiesStayOutOfBackups() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try machine(in: home)
        func excluded(_ url: URL) throws -> Bool? {
            // A fresh URL, so a cached value can't answer.
            try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        let snapshot = try files.commitSnapshot(files.draftSnapshot())
        let copy = try files.duplicate(identifier: Data([9]), macAddress: "")
        let folder = files.directory.appendingPathComponent("Snapshots")
        for url in [files.disk, files.auxiliaryStorage, folder, copy.disk, copy.auxiliaryStorage] {
            #expect(try excluded(url) == true, "\(url.path)")
        }
        #expect(try excluded(folder.appendingPathComponent("\(snapshot.id.uuidString)/Disk.img")) == true)
    }

    private func temporaryHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-mac-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
