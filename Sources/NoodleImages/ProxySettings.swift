import Foundation
import NoodleCore

/// Proxy choice for registry traffic (and, optionally, for new containers). On-demand: nothing runs unless a proxy is set.
public struct ProxySettings: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable { case system, custom, off }
    public var mode: Mode
    /// `http://[user:password@]host:port`, or `socks5://` / `socks5h://` for a SOCKS5 proxy. Used when `mode == .custom`.
    public var url: String?
    /// Hosts that skip the custom proxy: `host`, `.domain`, `*.domain`, an IPv4 address, an IPv4 CIDR, or `*`.
    public var exceptions: [String]
    /// Add `HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY` to new containers that do not set them. Credentials are never injected.
    public var injectIntoContainers: Bool

    public static let redactedPassword = "***"

    public init(mode: Mode = .system, url: String? = nil, exceptions: [String] = [], injectIntoContainers: Bool = false) {
        self.mode = mode; self.url = url; self.exceptions = exceptions; self.injectIntoContainers = injectIntoContainers
    }

    /// Fields other than `mode` may be left out of a request or an older stored file.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .system
        url = try c.decodeIfPresent(String.self, forKey: .url)
        exceptions = try c.decodeIfPresent([String].self, forKey: .exceptions) ?? []
        injectIntoContainers = try c.decodeIfPresent(Bool.self, forKey: .injectIntoContainers) ?? false
    }

    public struct Endpoint: Sendable, Equatable {
        public var host: String
        public var port: Int
        public var user: String?
        public var password: String?
    }

    /// The custom proxy, or nil when the mode is not custom or the URL is unusable.
    public var endpoint: Endpoint? {
        guard mode == .custom, let url, let c = URLComponents(string: url), c.scheme?.lowercased() == "http", let host = c.host, !host.isEmpty else { return nil }
        return Endpoint(host: host, port: c.port ?? 80, user: c.user?.removingPercentEncoding, password: c.password?.removingPercentEncoding)
    }

    public func validate() throws {
        guard mode == .custom else { return }
        if let raw = url, raw.lowercased().hasPrefix("socks") {
            guard SocksProxy.parse(raw) != nil else { throw ImageError.invalid("a SOCKS5 proxy needs a socks5://host:port or socks5h://host:port URL") }
            return
        }
        guard let url, let c = URLComponents(string: url), c.scheme?.lowercased() == "http", let h = c.host, !h.isEmpty else {
            throw ImageError.invalid("a custom proxy needs an http://, socks5:// or socks5h:// URL with a host and port")
        }
        if let p = c.port, !(1...65535).contains(p) { throw ImageError.invalid("proxy port out of range") }
    }

    /// Settings safe to show: the password in the URL is replaced.
    public var redacted: ProxySettings {
        var r = self
        if let url, var c = URLComponents(string: url), c.password != nil { c.password = Self.redactedPassword; r.url = c.string }
        return r
    }

    /// A submitted `***` password means "keep the stored one".
    public func restoringPassword(from old: ProxySettings) -> ProxySettings {
        guard let url, var c = URLComponents(string: url), c.password == Self.redactedPassword else { return self }
        c.password = old.url.flatMap(URLComponents.init(string:))?.password
        var r = self; r.url = c.string
        return r
    }

    /// True when `host` should connect directly. Applies to the custom mode only.
    public func bypasses(_ host: String) -> Bool { ProxyExceptions.matches(host, in: exceptions) }

    /// The custom SOCKS5 proxy (`socks5://` or `socks5h://`), or nil.
    public var socks: SocksProxy? { mode == .custom ? url.flatMap(SocksProxy.parse) : nil }

    // MARK: persistence

    public static func load(from url: URL) -> ProxySettings {
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(ProxySettings.self, from: d) else { return ProxySettings() }
        return s
    }

    public func save(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        // Born 0600 so the password is never readable under the umask, then renamed over the old file.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
