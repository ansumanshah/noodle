import Foundation
import Network

/// The SOCKS5 route in force, and where it came from.
public struct SocksRoute: Sendable, Equatable {
    public enum Source: String, Sendable { case settings, environment, system }
    public var proxy: SocksProxy
    public var exceptions: [String]
    public var source: Source

    public func bypasses(_ host: String) -> Bool { ProxyExceptions.matches(host, in: exceptions) }
}

/// Decides which SOCKS5 proxy, if any, Noodle's own network traffic uses (ADR 0032).
/// Order: Noodle settings, then `ALL_PROXY`, then the macOS system setting.
public enum ProxyResolver {
    /// The part of `proxy.json` that matters here; other keys are ignored.
    public struct Choice: Codable, Sendable, Equatable {
        public var mode: String
        public var url: String?
        public var exceptions: [String]
        public init(mode: String = "system", url: String? = nil, exceptions: [String] = []) {
            self.mode = mode; self.url = url; self.exceptions = exceptions
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "system"
            url = try c.decodeIfPresent(String.self, forKey: .url)
            exceptions = try c.decodeIfPresent([String].self, forKey: .exceptions) ?? []
        }
        public static func load(from file: URL) -> Choice {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Choice.self, from: $0) } ?? Choice()
        }
    }

    public static func resolve(_ choice: Choice, environment: [String: String], system: [String: Any],
                               password: (SocksProxy) -> String? = KeychainProxyPassword.lookup) -> SocksRoute? {
        var route: SocksRoute
        switch choice.mode {
        case "off": return nil
        case "custom":
            guard let raw = choice.url, let p = SocksProxy.parse(raw) else { return nil }
            route = SocksRoute(proxy: p, exceptions: choice.exceptions, source: .settings)
        default:
            if let p = (environment["all_proxy"] ?? environment["ALL_PROXY"]).flatMap(SocksProxy.parse) {
                let no = (environment["no_proxy"] ?? environment["NO_PROXY"] ?? "").split(separator: ",").map(String.init)
                route = SocksRoute(proxy: p, exceptions: choice.exceptions + no, source: .environment)
            } else if let r = fromSystem(system, extra: choice.exceptions) {
                route = r
            } else { return nil }
        }
        if route.proxy.user != nil, route.proxy.password == nil { route.proxy.password = password(route.proxy) }
        return route
    }

    private static func fromSystem(_ s: [String: Any], extra: [String]) -> SocksRoute? {
        func on(_ k: String) -> Bool { (s[k] as? NSNumber)?.boolValue == true }
        // CFNetwork prefers a web proxy when both exist; leave that case to it.
        guard on("SOCKSEnable"), !on("HTTPEnable"), !on("HTTPSEnable"), !on("ProxyAutoConfigEnable"),
              let host = s["SOCKSProxy"] as? String, !host.isEmpty else { return nil }
        let port = (s["SOCKSPort"] as? NSNumber)?.intValue ?? 1080
        let list = (s["ExceptionsList"] as? [String] ?? []) + (on("ExcludeSimpleHostnames") ? ["<local>"] : [])
        return SocksRoute(proxy: SocksProxy(host: host, port: port), exceptions: extra + list, source: .system)
    }

    /// The route for this process, read on demand from the Noodle home, the environment and macOS.
    public static func current(paths: NoodlePaths = .resolve(), environment: [String: String] = ProcessInfo.processInfo.environment) -> SocksRoute? {
        resolve(Choice.load(from: paths.proxyFile), environment: environment, system: SystemProxySettings.read())
    }

    // MARK: curl and URLSession

    /// Variables for a curl child. curl takes credentials from the URL here, so they stay out of `ps`.
    public static func curlEnvironment(paths: NoodlePaths = .resolve(), environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let choice = Choice.load(from: paths.proxyFile)
        if choice.mode == "off" { return ["NO_PROXY": "*", "no_proxy": "*"] }
        guard let r = resolve(choice, environment: environment, system: SystemProxySettings.read()) else { return [:] }
        let no = r.exceptions.filter { $0 != "<local>" }.map { $0.hasPrefix("*.") ? String($0.dropFirst()) : $0 }.joined(separator: ",")
        var out = ["ALL_PROXY": r.proxy.curlURL, "all_proxy": r.proxy.curlURL, "NO_PROXY": no, "no_proxy": no]
        // A scheme-specific variable would beat ALL_PROXY in curl, so a settings or system choice clears them.
        if r.source != .environment { for k in ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"] { out[k] = "" } }
        return out
    }

    /// Network.framework carries the name to the proxy, so URLSession always resolves remotely.
    public static func configuration(for route: SocksRoute) -> ProxyConfiguration? {
        guard let value = UInt16(exactly: route.proxy.port), let port = NWEndpoint.Port(rawValue: value) else { return nil }
        let c = ProxyConfiguration(socksv5Proxy: .hostPort(host: NWEndpoint.Host(route.proxy.host), port: port))
        if let u = route.proxy.user { c.applyCredential(username: u, password: route.proxy.password ?? "") }
        return c
    }

    /// Sets the SOCKS proxy on `config` when one applies to `host`.
    public static func apply(to config: URLSessionConfiguration, host: String?, route: SocksRoute? = current()) {
        guard let route, !route.bypasses(host ?? ""), let c = configuration(for: route) else { return }
        config.proxyConfigurations = [c]
    }

    /// `URLSession.shared` unless a SOCKS proxy applies to `host`.
    public static func session(for host: String?) -> URLSession {
        guard let route = current(), !route.bypasses(host ?? "") else { return .shared }
        let config = URLSessionConfiguration.ephemeral
        apply(to: config, host: host, route: route)
        return URLSession(configuration: config)
    }
}
