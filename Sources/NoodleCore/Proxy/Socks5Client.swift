import Foundation
import Darwin

public struct Socks5Error: Error, Equatable, CustomStringConvertible {
    public let description: String
    init(_ d: String) { description = d }
}

/// A blocking SOCKS5 client (RFC 1928, username/password RFC 1929). Used by `noodle doctor` to prove a proxy works.
/// Run it off any event loop.
public enum Socks5Client {
    /// Connects to the proxy, authenticates when it has a user, asks for `host:port` and returns the open descriptor.
    public static func connect(through proxy: SocksProxy, to host: String, port: UInt16, timeout: TimeInterval = 8) throws -> Int32 {
        let fd = try dial(proxy.host, UInt16(proxy.port), timeout)
        do {
            var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            try greet(fd, proxy)
            try request(fd, proxy, host, port)
            return fd
        } catch { Darwin.close(fd); throw error }
    }

    private static func greet(_ fd: Int32, _ proxy: SocksProxy) throws {
        let auth = proxy.user != nil
        try write(fd, auth ? [5, 2, 0, 2] : [5, 1, 0])
        let pick = try read(fd, 2)
        guard pick[0] == 5 else { throw Socks5Error("the proxy did not answer as SOCKS5") }
        switch pick[1] {
        case 0: return
        case 2 where auth:
            let u = Array((proxy.user ?? "").utf8), p = Array((proxy.password ?? "").utf8)
            guard u.count < 256, p.count < 256 else { throw Socks5Error("the proxy user name or password is longer than 255 bytes") }
            try write(fd, [1, UInt8(u.count)] + u + [UInt8(p.count)] + p)
            guard try read(fd, 2)[1] == 0 else { throw Socks5Error("the proxy rejected the user name or password") }
        case 0xFF: throw Socks5Error(auth ? "the proxy accepts none of the offered login methods" : "the proxy requires a user name and password")
        default: throw Socks5Error("the proxy chose an unsupported login method")
        }
    }

    private static func request(_ fd: Int32, _ proxy: SocksProxy, _ host: String, _ port: UInt16) throws {
        var address = [UInt8]()
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            address = [1] + withUnsafeBytes(of: &v4) { Array($0) }
        } else if inet_pton(AF_INET6, host, &v6) == 1 {
            address = [4] + withUnsafeBytes(of: &v6) { Array($0) }
        } else if proxy.remoteDNS {
            let name = Array(host.utf8)
            guard name.count < 256 else { throw Socks5Error("host name too long") }
            address = [3, UInt8(name.count)] + name
        } else {
            guard let ip = resolveIPv4(host) else { throw Socks5Error("cannot resolve \(host) on this Mac") }
            address = [1] + ip
        }
        try write(fd, [5, 1, 0] + address + [UInt8(port >> 8), UInt8(port & 0xff)])
        let head = try read(fd, 4)
        guard head[0] == 5 else { throw Socks5Error("the proxy did not answer as SOCKS5") }
        guard head[1] == 0 else { throw Socks5Error("the proxy could not reach \(host):\(port) (SOCKS reply \(head[1]))") }
        let tail: Int
        switch head[3] {
        case 1: tail = 6
        case 4: tail = 18
        case 3: tail = Int(try read(fd, 1)[0]) + 2
        default: throw Socks5Error("the proxy sent an unknown address type")
        }
        _ = try read(fd, tail)
    }

    // MARK: sockets

    private static func resolveIPv4(_ host: String) -> [UInt8]? {
        var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &found) == 0, let info = found else { return nil }
        defer { freeaddrinfo(found) }
        return info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
    }

    private static func dial(_ host: String, _ port: UInt16, _ timeout: TimeInterval) throws -> Int32 {
        var hints = addrinfo(); hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &found) == 0 else { throw Socks5Error("cannot resolve the proxy host \(host)") }
        defer { freeaddrinfo(found) }
        for info in sequence(first: found, next: { $0?.pointee.ai_next }) {
            guard let a = info?.pointee else { break }
            let fd = socket(a.ai_family, a.ai_socktype, a.ai_protocol)
            guard fd >= 0 else { continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var ok = Darwin.connect(fd, a.ai_addr, a.ai_addrlen) == 0
            if !ok, errno == EINPROGRESS {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                var e: Int32 = 0; var l = socklen_t(MemoryLayout<Int32>.size)
                ok = poll(&p, 1, Int32(timeout * 1000)) > 0 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &l) == 0 && e == 0
            }
            if ok { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK); return fd }
            Darwin.close(fd)
        }
        throw Socks5Error("cannot connect to the proxy at \(host):\(port)")
    }

    private static func write(_ fd: Int32, _ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress.map { $0 + sent }, bytes.count - sent, 0) }
            guard n > 0 else { throw Socks5Error("the proxy closed the connection") }
            sent += n
        }
    }

    private static func read(_ fd: Int32, _ count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count), got = 0
        while got < count {
            let n = out.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress.map { $0 + got }, count - got, 0) }
            guard n > 0 else { throw Socks5Error(n == 0 ? "the proxy closed the connection" : "the proxy did not answer in time") }
            got += n
        }
        return out
    }
}
