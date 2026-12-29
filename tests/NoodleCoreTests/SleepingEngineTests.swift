import Foundation
import Testing
@testable import NoodleCore

/// Whether a connection to the Docker socket would start the engine, which Noodle's own status checks must not do.
@Suite struct SleepingEngineTests {
    @Test func onlyAHeldSocketOfAStoppedEngineWouldStartOne() throws {
        let root = testFolder.appendingPathComponent("sleeping-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let run = root.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let socket = run.appendingPathComponent("docker.sock"), agent = root.appendingPathComponent("agent.plist")
        let held = SleepingEngine.socketPath(agent: agent)
        #expect(held == root.appendingPathComponent("agent.sock").path)
        try Data().write(to: URL(fileURLWithPath: held))
        try Data().write(to: socket)  // what an engine that made its own socket leaves
        try SleepingEngine.link(socket, to: held)
        #expect(!SleepingEngine.wouldStart(socket: socket.path, agent: agent))  // no agent

        var plist: [String: Any] = ["StandardErrorPath": root.appendingPathComponent("noodled.log").path]
        func write() throws { try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: agent) }
        try write()
        #expect(!SleepingEngine.wouldStart(socket: socket.path, agent: agent))  // an agent from an older Noodle
        plist.merge(SleepingEngine.agentEntries(agent: agent)) { $1 }
        try write()
        #expect(SleepingEngine.heldSocket(agent: agent) == held)
        #expect(SleepingEngine.wouldStart(socket: socket.path, agent: agent))
        #expect(!SleepingEngine.wouldStart(socket: root.appendingPathComponent("other.sock").path, agent: agent))
        let link = root.appendingPathComponent("link.sock")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: socket)
        #expect(SleepingEngine.wouldStart(socket: link.path, agent: agent))

        // launchd must not need access to the data disk to launch the process.
        plist.removeValue(forKey: "StandardErrorPath")
        plist["EnvironmentVariables"] = ["NOODLE_HOME": root.path]
        try write()
        #expect(SleepingEngine.wouldStart(socket: link.path, agent: agent))

        let lock = open(run.appendingPathComponent("noodled.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)  // not held by what other tests start
        #expect(!SleepingEngine.isRunning(runDirectory: run))
        #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
        #expect(SleepingEngine.isRunning(runDirectory: run))
        #expect(!SleepingEngine.wouldStart(socket: socket.path, agent: agent))
        plist["StandardErrorPath"] = root.appendingPathComponent("elsewhere/noodled.log").path
        try write()
        #expect(!SleepingEngine.wouldStart(socket: link.path, agent: agent))
        // A process another test is starting has a copy of the lock until it runs; unlocking lets go of every copy.
        #expect(flock(lock, LOCK_UN) == 0)
        close(lock)
        #expect(!SleepingEngine.isRunning(runDirectory: run))
    }

    @Test func anEngineThatCannotTakeTheSocketIsRecognised() throws {
        let file = testFolder.appendingPathComponent("engine-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(SleepingEngine.takesSocket(engine: file.path))  // missing: nothing says it is old
        try Data("an older engine".utf8).write(to: file)
        #expect(!SleepingEngine.takesSocket(engine: file.path))
        try Data("..._launch_activate_socket...".utf8).write(to: file)
        #expect(SleepingEngine.takesSocket(engine: file.path))
    }
}
