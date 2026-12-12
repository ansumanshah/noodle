import Foundation

/// A SOCKS5 proxy endpoint. The password never appears in `description`, logs or errors.
public struct SocksProxy: Sendable, Equatable, CustomStringConvertible {
    public var host: String
    public var port: Int
    public var user: String?
    public var password: String?
    /// `socks5h://` and system proxies: the proxy resolves names. `socks5://` resolves them on the Mac (curl downloads only).
    public var remoteDNS: Bool

    public init(host: String, port: Int = 1080, user: String? = nil, password: String? = nil, remoteDNS: Bool = true) {
        self.host = host; self.port = port; self.user = user; self.password = password; self.remoteDNS = remoteDNS
    }

    /// `socks5://[user[:password]@]host[:port]` or `socks5h://...`. Nil for any other scheme or a missing host.
    public static func parse(_ raw: String) -> SocksProxy? {
        guard let c = URLComponents(string: raw.trimmingCharacters(in: .whitespaces)), let scheme = c.scheme?.lowercased(),
              scheme == "socks5" || scheme == "socks5h",
              let host = c.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else { return nil }
        let port = c.port ?? 1080
        guard (1...65535).contains(port) else { return nil }
        return SocksProxy(host: host, port: port, user: c.user?.removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 },
                          password: c.password?.removingPercentEncoding, remoteDNS: scheme == "socks5h")
    }

    /// Full URL for curl, credentials included. Hand it to a child through its environment, never its arguments.
    public var curlURL: String {
        var c = URLComponents()
        c.scheme = remoteDNS ? "socks5h" : "socks5"
        c.user = user; c.password = password
        c.host = host.contains(":") ? "[" + host + "]" : host
        c.port = port
        return c.string ?? ""
    }

    public var description: String {
        let who = user.map { $0 + (password == nil ? "" : ":***") + "@" } ?? ""
        return "\(remoteDNS ? "socks5h" : "socks5")://\(who)\(host.contains(":") ? "[\(host)]" : host):\(port)"
    }
}

/// Host exception matching shared by every proxy route: `host`, `.domain`, `*.domain`, an IPv4 address, an IPv4 CIDR,
/// `*`, and `<local>` (a name without a dot).
public enum ProxyExceptions {
    public static func matches(_ host: String, in exceptions: [String]) -> Bool {
        let h = host.lowercased()
        for raw in exceptions {
            let e = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if e.isEmpty { continue }
            if e == "*" || e == h { return true }
            if e == "<local>" { if !h.contains(".") && !h.contains(":") { return true }; continue }
            if e.hasPrefix("*.") || e.hasPrefix(".") {
                let suffix = e.hasPrefix("*.") ? String(e.dropFirst(1)) : e
                if h.hasSuffix(suffix) || h == String(suffix.dropFirst()) { return true }
            } else if h.hasSuffix("." + e) { return true }
            if e.contains("/"), cidr(e, contains: h) { return true }
        }
        return false
    }

    static func ipv4(_ s: String) -> UInt32? {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        var v: UInt32 = 0
        for x in p { guard let b = UInt8(x) else { return nil }; v = v << 8 | UInt32(b) }
        return v
    }

    static func cidr(_ range: String, contains host: String) -> Bool {
        let parts = range.split(separator: "/")
        guard parts.count == 2, let base = ipv4(String(parts[0])), let bits = Int(parts[1]), (0...32).contains(bits),
              let ip = ipv4(host) else { return false }
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits)
        return ip & mask == base & mask
    }
}
