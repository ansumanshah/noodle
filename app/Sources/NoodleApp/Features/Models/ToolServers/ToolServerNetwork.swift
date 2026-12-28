import Foundation
import NoodleCore

/// Turns what a server may reach into the engine's egress rules, which the guest enforces inside the container's own
/// network namespace. This Mac, its loopback services, the local network and other containers are never on the list.
enum ToolServerNetwork {
    static let label = "dev.getnoodle.tools"
    /// The user network of servers with internet. Its DNS answers on the container's own loopback, so names work even
    /// though the Mac and the gateway are out of reach.
    static let name = "noodle-tools"
    static let maximumSites = 12

    /// IPv4 without the private, shared, link-local and multicast ranges: 10/8, 172.16/12, 192.168/16, 100.64/10 (which
    /// Tailscale uses), 169.254/16 and 224/3. A policy holds 32 rules, so a few public blocks beside those are left out too.
    static let publicAddresses = [
        "0.0.0.0/5", "8.0.0.0/7", "11.0.0.0/8", "12.0.0.0/6", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/3", "96.0.0.0/6",
        "100.0.0.0/10", "100.128.0.0/9", "101.0.0.0/8", "102.0.0.0/7", "104.0.0.0/5", "112.0.0.0/4", "128.0.0.0/3", "160.0.0.0/5",
        "168.0.0.0/8", "169.0.0.0/9", "170.0.0.0/7", "172.64.0.0/10", "172.128.0.0/9", "173.0.0.0/8", "174.0.0.0/7", "176.0.0.0/4",
        "192.0.0.0/9", "192.128.0.0/11", "192.192.0.0/10", "193.0.0.0/8", "194.0.0.0/7", "196.0.0.0/6", "200.0.0.0/5", "208.0.0.0/4",
    ]

    /// The parts of a container's setup that decide what it reaches.
    struct Plan: Equatable, Sendable {
        var mode: String
        var egress: String
        /// `name:address` lines for its hosts file.
        var hosts: [String] = []
        var dns: [String] = []
    }

    static func plan(_ network: ToolServer.Network, resolve: @Sendable (String) -> [String] = addresses) throws -> Plan {
        switch network {
        case .off: return Plan(mode: "none", egress: "")
        case .internet: return Plan(mode: name, egress: publicAddresses.joined(separator: ","))
        case .sites(let sites):
            var rules: [String] = [], hosts: [String] = []
            for site in sites {
                let parts = site.split(separator: ":").map(String.init)
                let found = resolve(parts[0]).filter(isPublic).prefix(max(1, GuestEgressRule.maxRules / sites.count))
                guard !found.isEmpty else { throw ToolServerProblem(String(localized: "Could not find \(parts[0]). Check the name and this Mac’s internet connection.")) }
                rules += found.map { "\($0):\(parts.count > 1 ? parts[1] : "443")" }
                hosts += found.map { "\(parts[0]):\($0)" }
            }
            // No name server at all: only the names above resolve, and a lookup cannot carry data out.
            return Plan(mode: "bridge", egress: rules.joined(separator: ","), hosts: hosts, dns: ["127.0.0.1"])
        }
    }

    static func isPublic(_ address: String) -> Bool {
        guard let value = number(address) else { return false }
        return publicAddresses.contains { range in
            let parts = range.split(separator: "/")
            guard let base = number(String(parts[0])), let bits = UInt32(parts[1]) else { return false }
            return value >> (32 - bits) == base >> (32 - bits)
        } && value >> 24 != 0 && value >> 24 != 127
    }

    private static func number(_ address: String) -> UInt32? {
        let octets = address.split(separator: ".").compactMap { UInt8($0) }
        return octets.count == 4 ? octets.reduce(0) { $0 << 8 | UInt32($1) } : nil
    }

    /// IPv4 addresses of a name, asked from this Mac.
    static let addresses: @Sendable (String) -> [String] = { host in
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0,
                             ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var result: [String] = [], next = list
        while let item = next {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(item.pointee.ai_addr, item.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !result.contains(address) { result.append(address) }
            }
            next = item.pointee.ai_next
        }
        return result
    }
}
