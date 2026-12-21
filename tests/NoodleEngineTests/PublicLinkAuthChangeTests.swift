import Foundation
import Testing
@testable import NoodleEngine

/// `--auth user:pass`, HTTP Basic for scripts, and turning a live link's password on, off or to a new one.
@Suite struct PublicLinkAuthChangeTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func gate(user: String? = nil) -> LinkAuthGate {
        LinkAuthGate(password: PasswordHash(password: "open sesame", rounds: 1000), user: user, perIP: LoginLimiter(free: 2, base: 30, cap: 900))
    }
    private func basic(_ pair: String, ip: String = "1.2.3.4") -> LinkRequest {
        LinkRequest(method: "GET", target: "/", headers: [(name: "Authorization", value: "Basic " + Data(pair.utf8).base64EncodedString()),
                                                          (name: "CF-Connecting-IP", value: ip)])
    }
    private func status(_ d: LinkDecision) -> Int? { if case .respond(let s, _, _) = d { return s } else { return nil } }

    @Test func basicCredentialsPassAndNeverReachTheService() {
        let g = gate(user: "ann")
        guard case .pass(let headers) = g.decide(basic("ann:open sesame"), now: t0) else { Issue.record("expected pass"); return }
        #expect(!headers.contains { $0.name == "Authorization" })
        #expect(status(g.decide(basic("bob:open sesame"), now: t0)) == 401)
        // A passcode-only link accepts any user name.
        if case .pass = gate().decide(basic(":open sesame"), now: t0) {} else { Issue.record("passcode with empty user should pass") }
    }

    @Test func wrongBasicCredentialsShareTheLoginLockout() {
        let g = gate()
        #expect(status(g.decide(basic("x:nope"), now: t0)) == 401)
        #expect(status(g.decide(basic("x:nope"), now: t0)) == 401)
        #expect(status(g.decide(basic("x:nope"), now: t0)) == 429)
        #expect(status(g.decide(basic("x:open sesame"), now: t0)) == 429, "the right password waits too")
        #expect(status(g.decide(basic("not base64 at all"), now: t0)) == 429)
    }

    @Test func formNeedsTheUserNameWhenOneIsSet() {
        let g = gate(user: "ann")
        func login(_ body: String) -> LinkRequest {
            LinkRequest(method: "POST", target: LinkAuthGate.loginPath, headers: [], body: Data(body.utf8))
        }
        guard case .respond(_, _, let page) = g.decide(LinkRequest(method: "GET", target: "/", headers: []), now: t0) else { return }
        #expect(String(decoding: page, as: UTF8.self).contains("name=\"username\""))
        #expect(status(g.decide(login("username=bob&password=open+sesame"), now: t0)) == 401)
        #expect(status(g.decide(login("username=ann&password=open+sesame"), now: t0)) == 303)
    }

    @Test func aSessionWinsSoTheServiceKeepsItsOwnBasicAuth() {
        let g = gate()
        guard case .respond(_, let h, _) = g.decide(LinkRequest(method: "POST", target: LinkAuthGate.loginPath, headers: [],
                                                                 body: Data("password=open+sesame".utf8)), now: t0),
              let cookie = h.first(where: { $0.0 == "Set-Cookie" })?.1.split(separator: ";").first else { Issue.record("no cookie"); return }
        let request = LinkRequest(method: "GET", target: "/", headers: [(name: "Cookie", value: String(cookie)),
                                                                      (name: "Authorization", value: "Basic YXBwOmFwcA==")])
        guard case .pass(let headers) = g.decide(request, now: t0) else { Issue.record("expected pass"); return }
        #expect(headers.contains { $0.name == "Authorization" && $0.value == "Basic YXBwOmFwcA==" })
    }

    @Test func passwordRulesAreCheckedBeforeAnyHashing() async throws {
        await #expect(throws: EngineError.self) { try await Engine.linkGate(password: "short", user: nil) }
        await #expect(throws: EngineError.self) { try await Engine.linkGate(password: nil, user: "ann") }
        await #expect(throws: EngineError.self) { try await Engine.linkGate(password: "long enough", user: "a:b") }
        await #expect(throws: EngineError.self) { try await Engine.linkGate(password: "long enough", user: "a b") }
        let none = try await Engine.linkGate(password: nil, user: nil)
        #expect(none == nil)
    }

    @Test func aLiveProxyTurnsThePasswordOnAndOffWithoutANewPort() async throws {
        let upstream = try OneLineServer()
        let proxy = try PublicLinkProxy(gate: nil, upstreamPort: upstream.port)
        try await Task.detached { try proxy.start() }.value
        defer { proxy.stop(); upstream.stop() }
        #expect(try await fetch(proxy.port).hasPrefix("HTTP/1.1 200"))
        proxy.setGate(gate())
        #expect(try await fetch(proxy.port).hasPrefix("HTTP/1.1 401"))
        proxy.setGate(nil)
        #expect(try await fetch(proxy.port).hasPrefix("HTTP/1.1 200"))
        proxy.quiesce()
        #expect(((try? await fetch(proxy.port)) ?? "").isEmpty, "a stopping link refuses every request")
    }

    private func fetch(_ port: Int) async throws -> String {
        try await Task.detached {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                   sin_port: UInt16(port).bigEndian, sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
            let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }
            let request = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
            _ = request.withCString { send(fd, $0, strlen($0), 0) }
            var out = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = recv(fd, &buffer, buffer.count, 0)
                if n <= 0 { break }
                out.append(contentsOf: buffer[0..<n])
            }
            return String(decoding: out, as: UTF8.self)
        }.value
    }
}

/// Answers every connection with one 200 response, on a background thread.
private final class OneLineServer: @unchecked Sendable {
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
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = recv(c, &buffer, buffer.count, 0)
                let reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                _ = reply.withCString { send(c, $0, strlen($0), 0) }
                close(c)
            }
        }
    }
    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }
}
