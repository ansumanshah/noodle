import Darwin
import Foundation

/// A Docker API on a unix socket for the container core: one request per connection, as `DockerHTTP` sends them.
final class FakeDockerEngine: @unchecked Sendable {
    struct Request { let method, path: String; let body: Data; var stdin = Data() }
    enum Reply {
        case json(Int, Any)
        case raw(Int, Data)
        /// Upgrades the connection, reads standard input to its end when `readsInput`, then sends `frames` in pieces of `piece` bytes.
        case upgrade(frames: Data, readsInput: Bool, piece: Int)
        /// Upgrades and then says nothing, as a command that does not finish.
        case hang
    }

    let path = testFolder.appendingPathComponent("de-\(UUID().uuidString.prefix(8)).sock").path
    private let fd: Int32
    private let lock = NSLock()
    private var seen: [Request] = []
    var requests: [Request] { lock.withLock { seen } }

    init(_ answer: @escaping @Sendable (Request) -> Reply) throws {
        try? FileManager.default.createDirectory(at: testFolder, withIntermediateDirectories: true)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[i] = b } }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { throw POSIXError(.EADDRINUSE) }
        let fd = fd
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread { [self] in serve(client, answer) }
            }
        }
    }

    deinit { close(fd); unlink(path) }

    private func serve(_ client: Int32, _ answer: (Request) -> Reply) {
        defer { close(client) }
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, [Int32(1)], socklen_t(MemoryLayout<Int32>.size))
        var data = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16)
        func more() -> Bool {
            let count = read(client, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer[0..<count]) }
            return count > 0
        }
        while data.range(of: Data("\r\n\r\n".utf8)) == nil { guard more() else { return } }
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let length = head.first { $0.hasPrefix("Content-Length: ") }.flatMap { Int($0.dropFirst(16)) } ?? 0
        data = Data(data[end.upperBound...])
        while data.count < length { guard more() else { return } }
        let first = head[0].split(separator: " ").map(String.init)
        var request = Request(method: first[0], path: first[1], body: Data(data.prefix(length)))
        func send(_ bytes: Data) { _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, $0.count) } }
        func record() { lock.withLock { seen.append(request) } }
        switch answer(request) {
        case .json(let status, let object):
            record()
            let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            send(Data("HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body)
        case .raw(let status, let body):
            record()
            send(Data("HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body)
        case .upgrade(let frames, let readsInput, let piece):
            send(Data("HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\n".utf8))
            if readsInput {
                data = Data()
                while more() {}
                request.stdin = data
            }
            record()
            var start = frames.startIndex
            while start < frames.endIndex {
                let next = frames.index(start, offsetBy: piece, limitedBy: frames.endIndex) ?? frames.endIndex
                send(Data(frames[start..<next]))
                start = next
            }
        case .hang:
            record()
            send(Data("HTTP/1.1 101 UPGRADED\r\n\r\n".utf8))
            while more() {}
        }
    }

    static func frame(_ stream: UInt8, _ text: String) -> Data {
        let size = UInt32(text.utf8.count)
        return Data([stream, 0, 0, 0] + (0..<4).map { UInt8(truncatingIfNeeded: size >> (24 - 8 * $0)) } + Array(text.utf8))
    }

    /// An inspect reply for a container called `name`.
    static func container(name: String, labelled: Bool, running: Bool = true, port: Int? = nil) -> [String: Any] {
        ["Id": "id-\(name)", "Name": "/\(name)", "State": ["Status": running ? "running" : "exited", "Running": running, "ExitCode": running ? 0 : 3],
         "Config": ["Tty": false, "Labels": labelled ? ["dev.getnoodle.mcp": "1"] : [:], "Env": ["SECRET=hunter2"]],
         "NetworkSettings": ["Ports": port.map { ["\($0)/tcp": [["HostIp": "127.0.0.1", "HostPort": "50000"]]] } ?? [:]]]
    }
}
