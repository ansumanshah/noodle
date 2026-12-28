import Foundation

/// A server on 127.0.0.1 for tests: every connection goes to `answer` on one background thread and is closed after it.
final class LoopbackServer: Sendable {
    let port: UInt16
    private let fd: Int32

    init(port wanted: UInt16 = 0, answer: @escaping @Sendable (Int32) -> Void) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var address = sockaddr_in(sin_len: UInt8(length), sin_family: sa_family_t(AF_INET), sin_port: wanted.bigEndian,
                                  sin_addr: in_addr(s_addr: UInt32(0x7f000001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { close(fd); throw POSIXError(.EADDRINUSE) }
        (self.fd, port) = (fd, UInt16(bigEndian: address.sin_port))
        Thread.detachNewThread {
            while case let client = accept(fd, nil, nil), client >= 0 { answer(client); close(client) }
        }
    }

    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }

    static func send(_ text: String, to client: Int32) { _ = text.withCString { write(client, $0, strlen($0)) } }
}
