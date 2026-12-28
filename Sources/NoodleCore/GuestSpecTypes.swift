import Foundation

// MARK: - Container spec (docs/architecture/protocol.md "Container spec")

public struct GuestMount: Codable, Sendable, Equatable {
    public var kind: String          // bind | volume | tmpfs
    public var source: String
    public var target: String
    public var readOnly: Bool
    public var tmpfsSize: Int64
    public var noCopy: Bool?
    /// Volume mounts only: the folder inside the volume to mount instead of the whole volume. Nil mounts the volume.
    public var subpath: String?
    /// Mount options such as `noexec,size=1048576`: all of a tmpfs mount's, and the flags of a volume kept in memory.
    public var options: String?
    /// Fill an empty source from the image's folder at `target`, writing straight into it.
    public var seed: Bool?
    enum CodingKeys: String, CodingKey { case kind, source, target, readOnly = "read_only", tmpfsSize = "tmpfs_size", noCopy = "no_copy", subpath, options, seed }
    public init(kind: String, source: String = "", target: String, readOnly: Bool = false, tmpfsSize: Int64 = 0, noCopy: Bool = false, subpath: String? = nil,
                options: String? = nil) {
        self.kind = kind; self.source = source; self.target = target; self.readOnly = readOnly; self.tmpfsSize = tmpfsSize; self.noCopy = noCopy; self.subpath = subpath; self.options = options
    }
}

public struct GuestNetwork: Codable, Sendable, Equatable {
    public var name: String
    public var ip: String
    public var gateway: String
    public var prefix: Int
    public var mac: String
    public var ip6: String?
    public var prefix6: Int?
    public var gateway6: String?
    public init(name: String, ip: String, gateway: String, prefix: Int, mac: String = "") {
        self.name = name; self.ip = ip; self.gateway = gateway; self.prefix = prefix; self.mac = mac
    }
}

public struct GuestUlimit: Codable, Sendable, Equatable {
    public var name: String
    public var soft: Int64
    public var hard: Int64
    public init(name: String, soft: Int64, hard: Int64) { self.name = name; self.soft = soft; self.hard = hard }
}

/// The embedded DNS server for a container on a user network: its `--dns` servers and links.
public struct GuestResolver: Codable, Sendable, Equatable {
    public struct Link: Codable, Sendable, Equatable {
        public var alias: String
        public var target: String
        public init(alias: String, target: String) { self.alias = alias; self.target = target }
    }
    public var servers: [String]
    public var links: [Link]
    public init(servers: [String] = [], links: [Link] = []) { self.servers = servers; self.links = links }
}

/// One accept rule of a container's egress policy: IPv4 destination `ip/prefix`, and TCP `port` when not 0.
/// A container with a policy (label `dev.getnoodle.egress`) sends nothing else except over loopback and replies.
public struct GuestEgressRule: Codable, Sendable, Equatable {
    public var ip: String
    public var prefix: Int
    public var port: Int
    public init(ip: String, prefix: Int = 32, port: Int = 0) { self.ip = ip; self.prefix = prefix; self.port = port }

    public static let label = "dev.getnoodle.egress"
    public static let maxRules = 32
    /// Whoever joins has rights of its own there: NET_ADMIN removes the policy and NET_RAW goes around it.
    public static func joinRefusal(_ name: String) -> String {
        "\(name) has an egress policy (\(label)), so no other container can join its network or its processes"
    }

    /// Parses the label value: comma-separated `a.b.c.d[/prefix][:port]`. Empty means no egress at all.
    public static func parse(label value: String) -> [GuestEgressRule]? {
        let items = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard items.count <= maxRules else { return nil }
        var rules: [GuestEgressRule] = []
        for item in items {
            let hostPort = item.split(separator: ":", omittingEmptySubsequences: false)
            guard hostPort.count <= 2 else { return nil }
            var port = 0
            if hostPort.count == 2 { guard let p = Int(hostPort[1]), (1...65535).contains(p) else { return nil }; port = p }
            let cidr = hostPort[0].split(separator: "/", omittingEmptySubsequences: false)
            guard cidr.count <= 2 else { return nil }
            var prefix = 32
            if cidr.count == 2 { guard let p = Int(cidr[1]), (0...32).contains(p) else { return nil }; prefix = p }
            let octets = cidr[0].split(separator: ".", omittingEmptySubsequences: false)
            guard octets.count == 4, octets.allSatisfy({ $0.count <= 3 && UInt8($0) != nil }) else { return nil }
            rules.append(GuestEgressRule(ip: String(cidr[0]), prefix: prefix, port: port))
        }
        return rules
    }
}
