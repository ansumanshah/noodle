import Foundation
import NoodleCore
import Testing
@testable import NoodleData

@Suite struct ContainerLoginTests {
    // A different service now owns the port in an old discovery result. Never send it even a greeting.
    @Test func aStaleContainerListingCannotSendLoginBytesToTheNewListener() async throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0 && listen(fd, 1) == 0
            }
        }
        try #require(bound)
        let port = Int(address.sin_port.bigEndian)
        var request = DatabaseRequest(.query, containers: [.init(name: "old", image: "clickhouse",
            ports: [.init(inside: 8123, outside: port, address: "127.0.0.1")],
            environment: ["CLICKHOUSE_PASSWORD=" + UUID().uuidString], command: [])])
        request.name = "old"
        request.sql = "select 1"
        let listener = Task.detached {
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&event, 1, 1500) > 0 else { return false }
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return false }
            defer { Darwin.close(peer) }
            event.fd = peer
            var first: UInt8 = 0
            return poll(&event, 1, 1000) > 0 && recv(peer, &first, 1, 0) > 0
        }
        let unbound = await DatabaseAnswer.reply(request, record: DatabaseRecord(folder: nil))
        #expect(unbound.error != nil)
        request.containers[0].id = String(repeating: "b", count: 64)
        request.socketPath = "/tmp/absent-\(UUID().uuidString).sock"
        let reply = await DatabaseAnswer.reply(request, record: DatabaseRecord(folder: nil))
        #expect(reply.error != nil)
        #expect(await listener.value == false)
    }

    @Test func choosingAnotherDatabaseKeepsTheSamePrivateRoute() async throws {
        let original = try DataAddress("mongodb://127.0.0.1:40000/shop")
        let bound = try await original.bound(to: String(repeating: "a", count: 64), socket: "/tmp/unused.sock")
        let chosen = try bound.choosing("sales")
        let reader = try chosen.open(by: .app, record: DatabaseRecord(folder: nil))
        #expect(bound.port == original.port)
        #expect(chosen.port == original.port)
        #expect(chosen.tunnel === bound.tunnel)
        let port = try #require(bound.tunnel?.port)
        #expect(reader.address.port == port)
        #expect(reader.address.hosts == ["127.0.0.1:\(port)"])
        #expect(NoodleOwnedPorts.shared.contains(UInt16(port)))
        await reader.close()
    }

    @Test func aRefusedEngineUpgradeReceivesNoDriverBytes() async throws {
        let path = "/tmp/noodle-\(UUID().uuidString).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { Darwin.close(fd); unlink(path) }
        var local = sockaddr_un()
        local.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &local.sun_path) { $0.copyBytes(from: path.utf8) }
        let rc = withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(rc == 0 && listen(fd, 1) == 0)
        let id = String(repeating: "c", count: 64)
        let server = Task.detached { () -> Bool in
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&event, 1, 3000) > 0 else { return false }
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return false }
            defer { Darwin.close(peer) }
            _ = fcntl(peer, F_SETNOSIGPIPE, 1)
            event.fd = peer
            var bytes = [UInt8](repeating: 0, count: 1024)
            var header = Data()
            while header.count < 4096, header.range(of: Data("\r\n\r\n".utf8)) == nil {
                guard poll(&event, 1, 1000) > 0 else { return false }
                let n = recv(peer, &bytes, bytes.count, 0)
                guard n > 0 else { return false }
                header.append(contentsOf: bytes.prefix(n))
            }
            let expected = "POST /containers/\(id)/noodle/database?port=41823&inside=8123 HTTP/1.1\r\n"
            guard header.starts(with: expected.utf8), header.range(of: Data("\r\n\r\n".utf8))?.upperBound == header.endIndex,
                  poll(&event, 1, 100) == 0 else { return false }
            let refused = "HTTP/1.1 409 Conflict\r\nContent-Length: 0\r\n\r\n"
            guard send(peer, refused, refused.utf8.count, 0) > 0, poll(&event, 1, 2000) > 0 else { return false }
            return recv(peer, &bytes, bytes.count, 0) == 0
        }
        let address = try await DataAddress("clickhouse://127.0.0.1:41823/shop").bound(to: id, socket: path)
        let http = DataHTTP(address.transport)
        var request = try http.request("/", seconds: 1)
        request.httpMethod = "POST"
        await #expect(throws: DataRefusal.self) { try await http.send(request) }
        #expect(await server.value)
    }
}
