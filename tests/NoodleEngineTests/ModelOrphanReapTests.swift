import Darwin
import Foundation
import Testing
@testable import NoodleCLI

/// A recorded process group can belong to another program after a reboot; reaping must not signal it.
@Suite struct ModelOrphanReapTests {
    @Test(.tags(.slow)) func reapSignalsOnlyAGroupStillRunningTheRecordedRuntime() throws {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Without files of its own: it would keep whatever other tests have open at this moment for 30 seconds.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        try #require(posix_spawn(&pid, "/bin/sleep", nil, &attributes, argv, nil) == 0)
        defer { kill(pid, SIGKILL); var status: Int32 = 0; waitpid(pid, &status, 0) }

        let runner = ModelRunner(store: ModelStore(directory: try scratchDir("reap")))
        var session = ModelRunner.Session(id: "s", model: "m", host: "127.0.0.1", port: 1, executable: "/opt/not/our-runtime")
        session.process = ModelRunner.ProcessIdentity.read(pid)
        session.ownsProcessGroup = true
        runner.reapOrphan(session, termSeconds: 0.2)
        var status: Int32 = 0
        #expect(waitpid(pid, &status, WNOHANG) == 0, "an unrelated process group was signalled")
    }
}
