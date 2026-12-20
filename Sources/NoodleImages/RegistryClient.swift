import Foundation
import CFNetwork
import NoodleCore

/// Docker Registry v2 / OCI distribution client on URLSession.
public actor RegistryClient {
    let config: DockerConfig
    let transport: Transport
    struct Challenge { var scheme: String; var realm: String?; var service: String? }
    var challenges: [String: Challenge?] = [:]            // per host; .some(nil) = no auth needed
    var tokens: [String: (value: String, expires: Date)] = [:]   // per host + scope + identity
    var schemeForHost: [String: String] = [:]

    public init(config: DockerConfig = DockerConfig(), tempDirectory: URL) {
        self.config = config
        self.transport = Transport(tempDirectory: tempDirectory)
    }

    init(config: DockerConfig, tempDirectory: URL, sessionConfiguration: URLSessionConfiguration) {
        self.config = config
        self.transport = Transport(tempDirectory: tempDirectory, sessionConfiguration: sessionConfiguration)
    }

    // MARK: URL helpers

    /// Loopback `host:port` that answers Docker Hub pulls in the test suites (scripts/hub-cache.py), so repeated runs do not
    /// use up Hub's hourly limit. Anything but a loopback address is ignored. Pushes and logins always go to Hub.
    static let hubCache = hubCache(ProcessInfo.processInfo.environment)
    nonisolated static func hubCache(_ environment: [String: String]) -> String? {
        environment["NOODLE_TEST_HUB_CACHE"].flatMap { $0.hasPrefix("127.0.0.1:") && UInt16($0.dropFirst(10)) != nil ? $0 : nil }
    }

    func pullBase(for ref: ImageReference) async -> (scheme: String, host: String) {
        if ref.domain == ImageReference.hubDomain, let cache = Self.hubCache { return ("http", cache) }
        return await base(for: ref)
    }

    func base(for ref: ImageReference) async -> (scheme: String, host: String) {
        await base(host: ref.registryHost, localHTTP: ref.isLocalHTTPAllowed)
    }

    func base(host: String, localHTTP: Bool) async -> (scheme: String, host: String) {
        if let s = schemeForHost[host] { return (s, host) }
        if localHTTP {
            // try https first, fall back to plain http for local dev registries
            var scheme = "http"
            if let url = URL(string: "https://\(host)/v2/"), (try? await transport.data(URLRequest(url: url, timeoutInterval: 3))) != nil {
                scheme = "https"
            }
            schemeForHost[host] = scheme
            return (scheme, host)
        }
        schemeForHost[host] = "https"
        return ("https", host)
    }

    nonisolated static func describe(_ error: Error) -> String {
        (error as? URLError)?.localizedDescription ?? "\(error)"
    }
}
