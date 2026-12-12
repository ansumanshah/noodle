import Foundation
import Darwin

/// An in-process SOCKS5 server for handshake tests. It records what the client asked for, then closes.
final class FakeSocks5Server: @unchecked Sendable {
    struct Seen: Equatable {
        var methods: [UInt8] = []
        var user: String?
        var password: String?
        var addressType: UInt8 = 0
        var target = ""
        var port: UInt16 = 0
    }

    let port: Int
    private let listener: Int32
    private let lock = NSLock()
    private var recorded: [Seen] = []
    var seen: [Seen] { lock.lock(); defer { lock.unlock() }; return recorded }

    /// `login` nil accepts without a password; otherwise only that user and password pass.
    init(login: (user: String, password: String)? = nil) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 8) == 0 else { throw POSIXError(.EADDRINUSE) }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        listener = fd
        port = Int(UInt16(bigEndian: addr.sin_port))
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                serve(client, login)
                close(client)
            }
        }
    }

    deinit { close(listener) }

    private func serve(_ fd: Int32, _ login: (user: String, password: String)?) {
        var seen = Seen()
        defer { lock.lock(); recorded.append(seen); lock.unlock() }
        guard let head = read(fd, 2), let methods = read(fd, Int(head[1])) else { return }
        seen.methods = methods
        if login != nil {
            guard methods.contains(2) else { reply(fd, [5, 0xFF]); return }
            reply(fd, [5, 2])
            guard let v = read(fd, 2), let user = read(fd, Int(v[1])), let l = read(fd, 1), let pass = read(fd, Int(l[0])) else { return }
            seen.user = String(decoding: user, as: UTF8.self); seen.password = String(decoding: pass, as: UTF8.self)
            guard seen.user == login?.user, seen.password == login?.password else { reply(fd, [1, 1]); return }
            reply(fd, [1, 0])
        } else {
            reply(fd, [5, 0])
        }
        guard let req = read(fd, 4) else { return }
        seen.addressType = req[3]
        switch req[3] {
        case 3:
            guard let n = read(fd, 1), let name = read(fd, Int(n[0])) else { return }
            seen.target = String(decoding: name, as: UTF8.self)
        case 1:
            guard let ip = read(fd, 4) else { return }
            seen.target = ip.map(String.init).joined(separator: ".")
        default: return
        }
        guard let p = read(fd, 2) else { return }
        seen.port = UInt16(p[0]) << 8 | UInt16(p[1])
        reply(fd, [5, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    }

    private func reply(_ fd: Int32, _ bytes: [UInt8]) { _ = send(fd, bytes, bytes.count, 0) }

    private func read(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count), got = 0
        while got < count {
            let n = out.withUnsafeMutableBytes { recv(fd, $0.baseAddress.map { $0 + got }, count - got, 0) }
            if n <= 0 { return nil }
            got += n
        }
        return out
    }
}
