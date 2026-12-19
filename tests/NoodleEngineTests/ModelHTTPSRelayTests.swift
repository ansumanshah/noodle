import Foundation
import Network
import NoodleCore
import Testing
@testable import NoodleCLI

/// A one-thread HTTP/1.0 stub on 127.0.0.1. `GET /stream` sends one chunk, waits for `release`, then sends the rest.
private final class StubServer: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    let release = DispatchSemaphore(value: 0)
    /// Signalled when the peer of `GET /watch` goes away (read returns 0), i.e. the relay closed its upstream connection.
    let watchEnded = DispatchSemaphore(value: 0)

    init(port wanted: UInt16 = 0) {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: wanted.bigEndian,
                                  sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(sock, $0, length)
                _ = listen(sock, 8)
                _ = getsockname(sock, $0, &length)
            }
        }
        fd = sock
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                serve(client)
            }
        }
    }

    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = read(client, &buffer, buffer.count)
        guard count > 0 else { return }
        let request = String(decoding: buffer[0..<count], as: UTF8.self)
        func send(_ text: String) { _ = text.withCString { write(client, $0, strlen($0)) } }
        guard request.contains("Authorization: Bearer k") else {
            return send("HTTP/1.0 401 Unauthorized\r\nContent-Length: 4\r\n\r\ndeny")
        }
        if request.hasPrefix("GET /keep") {
            send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
            var byte: UInt8 = 0
            _ = read(client, &byte, 1)
        } else if request.hasPrefix("GET /watch") {
            send("HTTP/1.0 200 OK\r\n\r\nfirst\n")
            var byte: UInt8 = 0
            while read(client, &byte, 1) > 0 {}
            watchEnded.signal()
        } else if request.hasPrefix("GET /stream") {
            send("HTTP/1.0 200 OK\r\n\r\nfirst\n")
            release.wait()
            send("second\n")
        } else {
            send("HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nok")
        }
    }
}

@Suite(.tags(.slow), .serialized) struct ModelHTTPSRelayTests {
    private let host = "test-mac.local"

    private struct Fixture {
        let dir: URL, ca: URL, relay: ModelHTTPSRelay, port: UInt16, stub: StubServer
        func cleanup() { relay.stop(); stub.stop(); try? FileManager.default.removeItem(at: dir) }
    }

    private func fixture(maxConnections: Int = 64, handshake: Double = 10, loopbackOnly: Bool = true) throws -> Fixture {
        let dir = try scratchDir("relay")
        let authority = ModelLANCA(root: dir, host: host)
        let bundle = try authority.identityBundle(ip: nil).bundle
        let stub = StubServer()
        let target = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: stub.port)!)
        let relay = try ModelHTTPSRelay(identity: ModelHTTPSRelay.identity(bundle: bundle), port: 0, loopbackOnly: loopbackOnly,
                                        maxConnections: maxConnections, handshakeSeconds: handshake) { target }
        return Fixture(dir: dir, ca: authority.certificate, relay: relay, port: try relay.start(), stub: stub)
    }

    /// A real TLS client (curl) that resolves the Mac's name to loopback. `ca` nil trusts nothing extra.
    private func curl(_ f: Fixture, path: String = "/", key: Bool = true, trusting ca: Bool = true) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["--disable", "--noproxy", "*", "-sS", "-N", "--max-time", "20", "--resolve", "\(host):\(f.port):127.0.0.1"]
            + (ca ? ["--cacert", f.ca.path] : []) + (key ? ["-H", "Authorization: Bearer k"] : []) + ["-w", "\n%{http_code}", "https://\(host):\(f.port)\(path)"]
        return process
    }

    private func output(_ process: Process) throws -> (status: Int32, text: String) {
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func clientTrustingTheAuthorityGetsTheAnswerAndOneThatDoesNotFails() throws {
        let f = try fixture(); defer { f.cleanup() }
        let good = try output(curl(f))
        #expect(good.status == 0 && good.text == "ok\n200")
        #expect(try output(curl(f, trusting: false)).status != 0)
    }

    @Test func requestWithoutTheKeyIsRefusedByTheServerBehindIt() throws {
        let f = try fixture(); defer { f.cleanup() }
        let denied = try output(curl(f, key: false))
        #expect(denied.text == "deny\n401")
    }

    @Test func phoneChatPageNeedsNoKeyHoldsNoSecretAndNothingElseIsOpen() throws {
        let f = try fixture(); defer { f.cleanup() }
        let page = try output(curl(f, path: "/chat", key: false))
        #expect(page.status == 0 && page.text == ModelPhonePage.html + "\n200")
        #expect(try output(curl(f, path: "/chatx", key: false)).text == "deny\n401")
        #expect(try output(curl(f, path: "/chat/completions", key: false)).text == "deny\n401")
        #expect(!ModelPhonePage.html.contains("innerHTML"))
    }

    @Test func phoneChatPageOpensOnAConnectionThatAlreadyCarriedARequest() throws {
        let f = try fixture(); defer { f.cleanup() }
        let process = curl(f, path: "/keep")
        // curl sends the second URL on the connection the first one left open; %{num_connects} is 0 for it.
        process.arguments = ["-w", "|%{num_connects}|"] + (process.arguments ?? []).filter { $0 != "-w" && $0 != "\n%{http_code}" }
            + ["https://\(host):\(f.port)/chat"]
        #expect(try output(process).text == "ok|1|" + ModelPhonePage.html + "|0|")
    }

    @Test func streamedResponseArrivesBeforeItEnds() throws {
        let f = try fixture(); defer { f.cleanup() }
        let process = curl(f, path: "/stream")
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = Pipe()
        try process.run()
        let first = pipe.fileHandleForReading.availableData
        #expect(String(decoding: first, as: UTF8.self).hasPrefix("first"))
        f.stub.release.signal()
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        #expect(String(decoding: rest, as: UTF8.self).hasPrefix("second"))
        process.waitUntilExit()
    }

    @Test func stoppingClosesThePort() throws {
        let f = try fixture(); defer { f.cleanup() }
        #expect(try output(curl(f)).status == 0)
        f.relay.stop()
        #expect(try output(curl(f)).status != 0)
    }

    @Test func idleHandshakeIsDroppedAndTheConnectionCapHolds() throws {
        let f = try fixture(maxConnections: 1, handshake: 0.5); defer { f.cleanup() }
        func dial() -> Int32 {
            let sock = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: f.port.bigEndian,
                                      sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            return sock
        }
        func closedWithin(_ sock: Int32) -> TimeInterval {
            let start = Date(); var byte: UInt8 = 0
            _ = read(sock, &byte, 1)  // 0 or an error once the relay hangs up; blocks to the 5 s limit otherwise
            return Date().timeIntervalSince(start)
        }
        let first = dial(), second = dial()
        #expect(closedWithin(second) < 2)   // over the cap: hung up at once
        #expect(closedWithin(first) < 3)    // never spoke TLS: dropped at the handshake limit
        #expect(try output(curl(f)).text == "ok\n200")   // both slots are free again
        close(first); close(second)
    }

    @Test func clientLeavingMidStreamClosesTheServerConnection() throws {
        let f = try fixture(); defer { f.cleanup() }
        let process = curl(f, path: "/watch")
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = Pipe()
        try process.run()
        #expect(String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).hasPrefix("first"))
        process.terminate(); process.waitUntilExit()
        #expect(f.stub.watchEnded.wait(timeout: .now() + 5) == .success)  // the model would stop generating
    }

    @Test func relayKeepsWorkingWhenTheServerBehindItRestarts() throws {
        let f = try fixture(); defer { f.cleanup() }
        #expect(try output(curl(f)).text == "ok\n200")
        f.stub.stop()
        let again = StubServer(port: f.stub.port); defer { again.stop() }
        #expect(try output(curl(f)).text == "ok\n200")
    }

    @Test func listensOnIPv4OnlyBecauseTheServerBehindItDoes() throws {
        let f = try fixture(loopbackOnly: false); defer { f.cleanup() }
        func connects(_ family: Int32) -> Bool {
            let sock = socket(family, SOCK_STREAM, 0); defer { close(sock) }
            if family == AF_INET6 {
                var a = sockaddr_in6(); a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); a.sin6_family = sa_family_t(AF_INET6)
                a.sin6_port = f.port.bigEndian; a.sin6_addr = in6addr_loopback
                return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } } == 0
            }
            var a = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: f.port.bigEndian,
                                sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
            return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
        }
        #expect(connects(AF_INET))
        #expect(!connects(AF_INET6))
    }

    @Test func relayReachesTheServerThroughTheLANAddressNotLoopback() throws {
        guard ModelNetworkAddress.lanIPv4() != nil else { return }
        guard case .hostPort(let host, _)? = ModelHTTPS.upstream(port: 11345) else { Issue.record("no upstream"); return }
        #expect("\(host)" != "127.0.0.1" && !"\(host)".hasPrefix("127."))
    }

    @Test func endpointOutputAddsHTTPSFieldsAndKeepsTheOldOnes() throws {
        let ca = URL(fileURLWithPath: "/tmp/x/ca.pem")
        let info = ModelHTTPS.info(httpsPort: 11346, note: nil, host: "test-mac.local", ip: "192.168.1.20", ca: ca)
        #expect(info.httpsBaseURL == "https://test-mac.local:11346/v1" && info.httpsBaseURLByAddress == "https://192.168.1.20:11346/v1")
        #expect(info.lines.last == ModelHTTPS.trustSentence && info.lines.contains("Certificate authority file: /tmp/x/ca.pem"))
        #expect(ModelHTTPS.info(httpsPort: 11346, note: nil, host: "m", ip: "8.8.8.8", ca: ca).httpsBaseURLByAddress == nil)
        let off = ModelHTTPS.info(httpsPort: nil, note: "port 11346 is in use", host: "m", ip: nil, ca: ca)
        #expect(off.lines == ["HTTPS network address is off: port 11346 is in use"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ModelHTTPS.Merged(
            base: ModelNetworkAddress.Report(enabled: true, url: "http://m.local:11345/v1", ipURL: nil), https: info))) as? [String: Any]
        #expect(json?["url"] as? String == "http://m.local:11345/v1" && json?["enabled"] as? Bool == true)
        #expect(json?["httpsBaseURL"] as? String == "https://test-mac.local:11346/v1" && json?["caCertificate"] as? String == "/tmp/x/ca.pem")
    }
}
