import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleCore
@testable import NoodleVM

/// Container exit, restart and VM-death paths that broke once. No VM boots: the records are planted directly.
@Suite struct EngineExitRegressionTests {
    /// `docker rm -f` can land between a restart and its event; this used to trap the daemon.
    @Test func restartEventForARemovedContainerDoesNotCrash() async {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        await engine.emitRestarted("removed")
        #expect(await engine.containers.isEmpty)
    }

    @Test func manualStartResetsTheRestartCountAndBackoff() async {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        await engine.plant("a", status: .exited, restarts: 5)
        // The start itself fails (no such image); the reset happens first.
        await #expect(throws: EngineError.self) { try await engine.startContainer("a") }
        #expect(await engine.containers["a"]?.restartCount == 0)
        #expect(await engine.containers["a"]?.restartStep == nil)
    }

    @Test func vmDeathUnderARunningContainerAppliesItsRestartPolicy() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        await engine.plant("a", status: .running)
        await engine.vmDidStop(engine.main)
        #expect(try await waitUntil(timeout: .seconds(5)) { await engine.containers["a"]?.restartCount == 1 })
    }

    /// The VM stopping because the daemon is leaving is not a crash.
    @Test func exitDuringShutdownDoesNotRestart() async {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        await engine.plant("a", status: .exited)
        await engine.setShuttingDown()
        await engine.afterExit("a")
        #expect(await engine.containers["a"]?.status == .exited)
        #expect(await engine.containers["a"]?.restartCount == 0)
    }

    /// A symlinked data folder must keep the MAC of the real disk, or the guest comes up with a new lease.
    @Test func symlinkedDataFolderKeepsTheDiskMACAddress() throws {
        let dir = try scratchDir("mac"); defer { try? FileManager.default.removeItem(at: dir) }
        let real = NoodlePaths(root: dir.appendingPathComponent("real", isDirectory: true))
        try real.ensureDirectories()
        try FileManager.default.createDirectory(at: real.dataDisk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: real.dataDisk)
        let link = dir.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real.root)
        let settings = VMSettings(cpus: 2, memoryMiB: 2048)
        #expect(VMBootConfiguration(paths: NoodlePaths(root: link), settings: settings).macAddress
            == VMBootConfiguration(paths: real, settings: settings).macAddress)
    }
}

private extension Engine {
    func plant(_ id: String, status: ContainerStatus, restarts: Int = 0) {
        var host = HostConfig()
        host.RestartPolicy.Name = "always"
        var c = ContainerRecord(id: id, name: id, created: Date(), image: "i", imageID: "missing", config: ContainerConfig(), hostConfig: host)
        c.status = status
        c.restartCount = restarts
        if restarts > 0 { c.restartStep = restarts }
        containers[id] = c
    }

    func setShuttingDown() { shuttingDown = true }
}
