import Foundation
import Synchronization

/// A unix socket that gives one prepared answer per connection, in order, and keeps what it was asked.
final class AnsweringSocket: Sendable {
    struct Asked: Sendable, Equatable { var line: String; var body: String }
    struct Answer: Sendable { var status: Int; var body = "" }

    let path = "\(testFolder.path)/answers-\(UUID().uuidString.prefix(8)).sock"
    private let fd: Int32
    private let seen = Mutex<[Asked]>([])
    var asked: [Asked] { seen.withLock { $0 } }

    init(_ answers: [Answer]) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        self.fd = fd
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        precondition(bound == 0 && listen(fd, 4) == 0)
        Thread.detachNewThread { [weak self] in
            for answer in answers {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                let asked = Self.read(client)
                self?.seen.withLock { $0.append(asked) }
                let reply = Array("HTTP/1.1 \(answer.status) X\r\nContent-Length: \(answer.body.utf8.count)\r\nConnection: close\r\n\r\n\(answer.body)".utf8)
                _ = write(client, reply, reply.count)
                close(client)
            }
        }
    }

    deinit { close(fd); unlink(path) }

    /// The first line and the body, which is as long as Content-Length says.
    private static func read(_ client: Int32) -> Asked {
        var text = ""
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(client, &buffer, buffer.count)
            if count > 0 { text += String(decoding: buffer.prefix(count), as: UTF8.self) }
            let parts = text.components(separatedBy: "\r\n\r\n")
            let lines = parts[0].components(separatedBy: "\r\n")
            let length = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if count <= 0 || (parts.count > 1 && parts[1].utf8.count >= length) { return Asked(line: lines[0], body: parts.count > 1 ? parts[1] : "") }
        }
    }
}
