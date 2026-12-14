import Foundation

/// Resolves the hosts a run's proxy may dial, on the Mac, before the sandbox starts. The guest egress policy then lets
/// the proxy container reach only these addresses, and the proxy dials them instead of resolving names itself.
public enum AgentPins {
    /// IPv4 addresses for `host`, sorted, at most `AgentSandbox.maxPinsPerHost`. Empty when it does not resolve.
    @Sendable public static func resolve(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(first) }
        var ips: [String] = []
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            if let sa = ai.pointee.ai_addr, ai.pointee.ai_family == AF_INET {
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count)) != nil {
                    let ip = String(cString: buf)
                    if !ips.contains(ip) { ips.append(ip) }
                }
            }
            cur = ai.pointee.ai_next
        }
        return Array(ips.sorted().prefix(AgentSandbox.maxPinsPerHost))
    }

    /// Every host the proxy needs: the allow list, npm when registries are on, and the model upstream.
    public static func hosts(for config: AgentRunConfig) -> [String] {
        var hosts = config.allowHosts
        if config.registries, let npm = URL(string: AgentSandbox.npmRegistry)?.host { hosts.append(npm) }
        if let up = URL(string: config.upstream)?.host, !hosts.contains(up) { hosts.append(up) }
        return hosts
    }
}
