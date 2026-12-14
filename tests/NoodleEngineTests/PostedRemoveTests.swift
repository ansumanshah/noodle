import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleEngine
@testable import NoodleVM

/// `rm` does not wait for the guest's `remove`, so a refusal has to be caught and retried on its own.
@Suite struct PostedRemoveTests {
    @Test func aRefusedRemoveIsQueuedForTheNextBoot() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        let guest = GuestClient(vm: VMController(paths: paths, settings: VMSettings(cpus: 1, memoryMiB: 512)))
        await guest.setEventHandler { ev in Task { await engine.guestEvent(ev, from: engine.main) } }
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { close(fds[1]) }
        await guest.adopt(fds[0])

        await guest.post(GuestOp.remove, ["container": .string("refused")])
        var request = [UInt8](repeating: 0, count: 256)
        #expect(read(fds[1], &request, request.count) > 0)
        let reply = LengthPrefixed.encode(Data(#"{"id":1,"ok":false,"error":"container is running","errno":16}"#.utf8))
        #expect(reply.withUnsafeBytes { write(fds[1], $0.baseAddress, $0.count) } == reply.count)
        #expect(try await waitUntil(timeout: .seconds(5)) { await engine.pendingRemovals.containers == ["refused"] })
        await guest.disconnect()
    }
}
