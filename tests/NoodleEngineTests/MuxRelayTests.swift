import Foundation
@testable import NoodleEngine
import Testing

/// `MuxRelay` against a fake guest that echoes each connection back and answers eof with eof and close, as
/// guest/agent/src/relay_mux.zig does (docs/architecture/protocol.md, `relay_mux` frames).
@Suite struct MuxRelayTests {
    private static func pair() -> (Int32, Int32) {
        var p: [Int32] = [-1, -1]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &p) == 0)
        return (p[0], p[1])
    }

    /// Echo guest: returns data frames as they come, eof+close after the host's eof. Records the frame kinds.
    private static func fakeGuest(_ ch: FDChannel, kinds: LockedKinds) async {
        var buf = Data()
        while let chunk = try? await ch.read() {
            buf.append(chunk)
            while buf.count >= MuxRelay.headerLength {
                let b = [UInt8](buf.prefix(MuxRelay.headerLength))
                let id = b[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                let len = Int(b[5..<9].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                guard buf.count >= MuxRelay.headerLength + len else { break }
                let payload = Data(buf.dropFirst(MuxRelay.headerLength).prefix(len))
                buf = Data(buf.dropFirst(MuxRelay.headerLength + len))
                kinds.add(b[4])
                switch b[4] {
                case MuxRelay.Kind.data: try? await ch.write(MuxRelay.frame(id, MuxRelay.Kind.data, payload))
                case MuxRelay.Kind.eof:
                    try? await ch.write(MuxRelay.frame(id, MuxRelay.Kind.eof))
                    try? await ch.write(MuxRelay.frame(id, MuxRelay.Kind.close))
                default: break
                }
            }
        }
    }

    final class LockedKinds: @unchecked Sendable {
        private let lock = NSLock(); private var list: [UInt8] = []
        func add(_ k: UInt8) { lock.withLock { list.append(k) } }
        var all: [UInt8] { lock.withLock { list } }
    }

    @Test func concurrentConnectionsShareOneLinkAndKeepTheirBytes() async throws {
        let (hostLink, guestLink) = Self.pair()
        let guest = FDChannel(fd: guestLink)
        let kinds = LockedKinds()
        let opened = LockedKinds()
        let mux = MuxRelay {
            opened.add(0)
            return GuestStream(channel: FDChannel(fd: hostLink), leftover: Data())
        }
        let guestTask = Task { await Self.fakeGuest(guest, kinds: kinds) }

        let bodies = (0..<4).map { i in Data(repeating: UInt8(65 + i), count: 40_000 + i) }   // spans several frames
        let echoes = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for (i, body) in bodies.enumerated() {
                let (served, client) = Self.pair()
                group.addTask { await mux.serve(FDChannel(fd: served)); return (-1, Data()) }
                group.addTask {
                    let c = FDChannel(fd: client)
                    try await c.write(body)
                    c.shutdownWrite()
                    var got = Data()
                    while let d = try await c.read() { got.append(d) }
                    c.close()
                    return (i, got)
                }
            }
            var out: [Int: Data] = [:]
            for try await (i, d) in group where i >= 0 { out[i] = d }
            return out
        }
        for (i, body) in bodies.enumerated() { #expect(echoes[i] == body) }
        #expect(opened.all.count == 1)
        #expect(kinds.all.filter { $0 == MuxRelay.Kind.open }.count == 4)
        mux.stop()
        guest.close()
        guestTask.cancel()
    }
}
