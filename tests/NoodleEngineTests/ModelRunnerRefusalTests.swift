import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NoodleCore
import Testing
@testable import NoodleAPI
@testable import NoodleEngine

@Suite("ModelRunnerRefusal", .serialized)
struct ModelRunnerRefusalTests {
    /// A keyless POST is refused before its body is read. The 401 must still reach the container through the
    /// loopback relay when the body follows the head in a later write, as BusyBox wget sends it.
    @Test(arguments: [false, true]) func refusalReachesTheGuestWhileTheBodyIsUnread(bodyInSeparateWrite: Bool) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { group.shutdownGracefully { _ in } }
        let access = ModelRunnerAccess(key: String(repeating: "a", count: 64), port: 1)
        let server = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandlers([
                        ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .dropBytes)),
                        HTTPResponseEncoder(), ModelRunnerGuard(access: access)])
                }
            }.bind(host: "127.0.0.1", port: 0).get()
        defer { server.close(promise: nil) }
        let port = try #require(server.localAddress?.port)

        let relay = HostLoopbackRelay(paths: NoodlePaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-refusal-" + UUID().uuidString)),
                                      owned: NoodleOwnedPorts(directory: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-claims-" + UUID().uuidString)))
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        relay.serve(guestFD: pair[0])
        let fd = pair[1]
        defer { close(fd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let body = String(repeating: "x", count: 150)
        let head = "POST /v1/chat/completions HTTP/1.1\r\nHost: h\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
        let header = HostLoopback.header(.init(port: UInt16(port), gateway: UInt32(0xc0a84001).bigEndian))
        let first = Data(header) + Data((bodyInSeparateWrite ? head : head + body).utf8)
        _ = first.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        if bodyInSeparateWrite {
            try await Task.sleep(nanoseconds: 100_000_000)
            _ = body.withCString { send(fd, $0, strlen($0), 0) }
        }

        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            reply.append(contentsOf: chunk[0..<n])
        }
        #expect(String(decoding: reply, as: UTF8.self).hasPrefix("HTTP/1.1 401"))
    }
}
