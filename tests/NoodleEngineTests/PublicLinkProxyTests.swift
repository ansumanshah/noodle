import Foundation
import Testing
@testable import NoodleEngine

/// The gate's serial checks under a flood of guesses, and the no-password pass-through: half-close and large uploads.
@Suite struct PublicLinkProxyTests {
    @Test func aFloodOfWrongGuessesTripsTheLockoutOneAtATime() async {
        let gate = LinkAuthGate(password: PasswordHash(password: "open sesame", rounds: 1000), perIP: LoginLimiter(free: 3, base: 30, cap: 900))
        let header = "Basic " + Data("x:wrong guess".utf8).base64EncodedString()
        let request = LinkRequest(method: "GET", target: "/", headers: [(name: "Authorization", value: header),
                                                                         (name: "CF-Connecting-IP", value: "198.51.100.1")])
        let statuses = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<200 {
                group.addTask {
                    await withCheckedContinuation { done in
                        gate.check(request) { decision in
                            if case .respond(let status, _, _) = decision { done.resume(returning: status) } else { done.resume(returning: 200) }
                        }
                    }
                }
            }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        // Every attempt saw the ones before it: only the free ones were judged, the rest waited.
        #expect(statuses.filter { $0 == 401 }.count == 3)
        #expect(statuses.filter { $0 == 429 }.count == 197)
    }

    @Test func passThroughKeepsTheReplyAfterTheClientHalfClosesAndCarriesLargeUploads() async throws {
        let upstream = try CountingServer()
        let proxy = try PublicLinkProxy(gate: nil, upstreamPort: upstream.port)
        try await Task.detached { try proxy.start() }.value
        defer { proxy.stop(); upstream.stop() }
        let body = Data(repeating: 0x61, count: 1 << 20)
        let head = Data("POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        let reply = try await Task.detached { try Self.sendThenHalfClose(port: proxy.port, head + body) }.value
        #expect(reply.hasPrefix("HTTP/1.1 200"), "got: \(reply.prefix(80))")
        #expect(reply.hasSuffix("\(head.count + body.count)"), "every byte reached the service untouched")
    }

    /// Sends everything, shuts down the write side, then reads the reply to EOF.
    static func sendThenHalfClose(port: Int, _ data: Data) throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                               sin_port: UInt16(port).bigEndian, sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }
        var sent = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while sent < raw.count {
                let n = send(fd, base.advanced(by: sent), raw.count - sent, 0)
                guard n > 0 else { throw POSIXError(.EPIPE) }
                sent += n
            }
        }
        shutdown(fd, SHUT_WR)
        var out = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Reads each connection to EOF, then answers with the number of bytes it received.
private final class CountingServer: @unchecked Sendable {
    let fd: Int32
    let port: Int
    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: 0,
                               sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        guard listen(fd, 16) == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        self.fd = fd
        port = Int(UInt16(bigEndian: addr.sin_port))
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                var total = 0, buffer = [UInt8](repeating: 0, count: 64 << 10)
                while true {
                    let n = recv(c, &buffer, buffer.count, 0)
                    if n <= 0 { break }
                    total += n
                }
                let count = String(total)
                let reply = "HTTP/1.1 200 OK\r\nContent-Length: \(count.utf8.count)\r\nConnection: close\r\n\r\n\(count)"
                _ = reply.withCString { send(c, $0, strlen($0), 0) }
                close(c)
            }
        }
    }
    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }
}
