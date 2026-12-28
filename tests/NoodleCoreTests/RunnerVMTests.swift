import Darwin
import Foundation
import NoodleCore
import NoodleRunners
import Testing

@Suite struct RunnerVMTests {
    let root = testFolder.appendingPathComponent("runner-vm-\(UUID().uuidString)", isDirectory: true)

    private func base() throws -> URL {
        let base = root.appendingPathComponent("Base.noodlemac", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let json = #"{"osVersion":"27.2.1","osBuild":"26B131","cpus":4,"memory":4294967296,"hardwareModel":"","machineIdentifier":""}"#
        try Data(json.utf8).write(to: base.appendingPathComponent("Machine.json"))
        try Data("disk".utf8).write(to: base.appendingPathComponent("Disk.img"))
        try Data("aux".utf8).write(to: base.appendingPathComponent("AuxiliaryStorage"))
        return base
    }

    @Test func theSettingIsOffByDefaultAndAnUnreadableOneNeverMeansTheHost() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RunnerStore(paths: NoodlePaths(root: root))
        #expect(try store.vmSettings() == nil)
        try store.setVMSettings(RunnerVMSettings(base: "/x", xcode: "26"))
        #expect(try store.vmSettings() == RunnerVMSettings(base: "/x", xcode: "26"))
        try Data("junk".utf8).write(to: store.directory.appendingPathComponent("macos-vm.json"))
        #expect(throws: RunnerStoreError.self) { try store.vmSettings() }
        try store.setVMSettings(nil)
        #expect(try store.vmSettings() == nil)
    }

    @Test func aCloneIsItsOwnDiskAndTheSweepKeepsOnlyClonesInUse() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try base(), folder = RunnerVM.clones(of: base)
        let live = folder.appendingPathComponent("noodle-macos-live"), dead = folder.appendingPathComponent("noodle-macos-dead")
        // Another test spawning a process in parallel can hold a copy of the base's lock for a moment; a runner just
        // waits for the next poll, so the test retries the same way instead of failing on that window.
        func cloneRetrying(_ to: URL) throws -> Int32 {
            for _ in 0..<20 {
                do { return try RunnerVM.clone(base: base, to: to) } catch RunnerVMError.inUse { usleep(50_000) }
            }
            return try RunnerVM.clone(base: base, to: to)
        }
        let lock = try cloneRetrying(live)
        defer { DataFolderCopy.unlock(lock) }
        DataFolderCopy.unlock(try cloneRetrying(dead))
        try Data("changed".utf8).write(to: live.appendingPathComponent("Disk.img"))
        #expect(try String(contentsOf: base.appendingPathComponent("Disk.img"), encoding: .utf8) == "disk")
        #expect(!FileManager.default.fileExists(atPath: live.appendingPathComponent("Machine.json").path))
        RunnerVM.sweep(base: base)
        #expect(FileManager.default.fileExists(atPath: live.path))
        #expect(!FileManager.default.fileExists(atPath: dead.path))
    }

    @Test func aRunningOrSuspendedBaseIsNotCloned() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try base()
        let held = try #require(RunnerVM.lock(base))
        #expect(throws: RunnerVMError.inUse(base.path)) { try RunnerVM.check(base: base) }
        DataFolderCopy.unlock(held)
        try Data().write(to: base.appendingPathComponent("SavedState.vzvmsave"))
        #expect(throws: RunnerVMError.suspended(base.path)) { try RunnerVM.check(base: base) }
        #expect(throws: RunnerVMError.missing(root.path)) { try RunnerVM.check(base: root) }
    }

    /// The dry run: the real host and guest halves over a socket pair, with a stand-in for GitHub's run.sh.
    @Test(arguments: [0, 3]) func aFakeRunnerGetsTheConfigAndReportsItsExit(status: Int32) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let runner = root.appendingPathComponent("run.sh")
        let script = "#!/bin/sh\nseq 1 2000\necho \"got $ACTIONS_RUNNER_INPUT_JITCONFIG\"\necho noodle-exit 0\nexit \(status)\n"
        try Data(script.utf8).write(to: runner)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runner.path)
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let guest = pair[1]
        Thread.detachNewThread { RunnerVMWire.serve(fd: guest, runner: runner, environment: ["PATH": "/usr/bin:/bin"]); close(guest) }
        let log = root.appendingPathComponent("log")
        #expect(FileManager.default.createFile(atPath: log.path, contents: nil))
        let out = try FileHandle(forWritingTo: log)
        defer { try? out.close(); close(pair[0]) }
        #expect(RunnerVMWire.relay(fd: pair[0], jit: "c2VjcmV0", output: out.fileDescriptor) == status)
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text == (1...2000).map { "\($0)\n" }.joined() + "got c2VjcmV0\nnoodle-exit 0\n\n")
    }
}
