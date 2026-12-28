import Darwin
import Foundation
import NoodleCore

/// `driver_opts` of a network and of a container on it. Followed or refused by name: Compose does not show the warning a
/// network create returns, so a dropped option would go unnoticed (ADR 0044).
enum NetworkOptions {
    private static let prefix = "com.docker.network."
    private static let hostBinding = prefix + "bridge.host_binding_ipv4"
    private static let mtuKey = prefix + "driver.mtu"

    static func validate(_ request: NetworkCreateRequest) throws {
        if !["", "default"].contains(request.IPAM.Driver) {
            throw EngineError.invalid("IPAM driver \(request.IPAM.Driver) is not supported: Noodle has no network plugins. Remove the ipam driver; addresses then come from the subnet you give, or from a free one")
        }
        if request.Ingress || request.Scope == "swarm" || request.ConfigOnly || request.ConfigFrom?.Network.isEmpty == false {
            throw EngineError.invalid("Swarm networks are not supported. Remove --ingress, --scope swarm, --config-only and --config-from; you get an ordinary network on this Mac")
        }
        for (key, value) in (request.Options ?? [:]).sorted(by: { $0.key < $1.key }) where key.hasPrefix(prefix) {
            try check(key, value, request)
        }
    }

    private static func check(_ key: String, _ value: String, _ request: NetworkCreateRequest) throws {
        func on(_ asked: Bool, otherwise advice: String) throws {
            guard let given = bool(value) else { throw EngineError.invalid("invalid value \"\(value)\" for the network option \(key): use true or false") }
            guard given == asked else { throw EngineError.invalid("the network option \(key)=\(value) is not supported: \(advice)") }
        }
        switch String(key.dropFirst(prefix.count)) {
        case "bridge.host_binding_ipv4": _ = try hostAddress([key: value])
        case "driver.mtu": _ = try mtu([key: value], ipv6: request.EnableIPv6)
        // The Linux bridge cannot be seen from the Mac, so its name changes nothing.
        case "bridge.name", "bridge.default_bridge": break
        case "bridge.enable_icc":
            try on(true, otherwise: "containers on one network can always reach each other. Put services that must not on separate networks, then remove this option")
        case "bridge.enable_ip_masquerade":
            try on(true, otherwise: "containers would have no way out. If that is what you want, use --internal (internal: true in Compose) instead; otherwise remove this option")
        case "bridge.inhibit_ipv4": try on(false, otherwise: "containers reach the internet and Noodle's DNS through that address. Remove this option; the network then works as usual")
        case "bridge.gateway_mode_ipv4" where value == "nat", "bridge.gateway_mode_ipv6" where value == "nat": break
        case "bridge.gateway_mode_ipv4", "bridge.gateway_mode_ipv6":
            throw EngineError.invalid("the network option \(key)=\(value) is not supported, only nat. Remove this option; containers then reach the internet through your Mac, and only published ports can be reached. For a network without internet access use --internal (internal: true in Compose)")
        case "container_iface_prefix" where value == "eth": break
        case "container_iface_prefix":
            throw EngineError.invalid("the network option \(key)=\(value) is not supported. Remove it; interfaces in the container are then called eth0, eth1 and so on")
        case "enable_ipv4": try on(request.EnableIPv4 != false, otherwise: "use --ipv4 (enable_ipv4 in Compose)")
        case "enable_ipv6": try on(request.EnableIPv6, otherwise: "use --ipv6 (enable_ipv6 in Compose)")
        default: throw EngineError.invalid("the network option \(key) is not supported. Remove it; the network then works without what it asks for")
        }
    }

    /// The Mac address of published ports that name none. `0.0.0.0` counts as not set, so ports open on IPv6 too, as in Docker.
    static func hostAddress(_ options: [String: String]) throws -> String? {
        guard let value = options[hostBinding], !value.isEmpty else { return nil }
        var parsed = in_addr()
        guard inet_pton(AF_INET, value, &parsed) == 1 else {
            throw EngineError.invalid("invalid value \"\(value)\" for the network option \(hostBinding): it must be an IPv4 address such as 127.0.0.1")
        }
        return parsed.s_addr == 0 ? nil : value
    }

    /// Nil is the usual 1500. The smallest IPv6 allows is 1280.
    static func mtu(_ options: [String: String], ipv6: Bool) throws -> Int? {
        guard let value = options[mtuKey], !value.isEmpty, value != "0" else { return nil }
        let smallest = ipv6 ? 1280 : 68
        guard let mtu = Int(value), (smallest...65535).contains(mtu) else {
            throw EngineError.invalid("invalid value \"\(value)\" for the network option \(mtuKey): it must be a number from \(smallest) to 65535")
        }
        return mtu
    }

    /// The spellings Docker reads.
    private static func bool(_ value: String) -> Bool? {
        switch value {
        case "1", "t", "T", "true", "TRUE", "True": true
        case "0", "f", "F", "false", "FALSE", "False": false
        default: nil
        }
    }

    // MARK: - A container on a network

    /// `interface` is the name the container's interface on this network gets, when that is known.
    static func validate(_ endpoint: EndpointSettings?, network: String, interface: String?) throws {
        guard let endpoint else { return }
        if let address = endpoint.IPAMConfig?.LinkLocalIPs?.first {
            throw EngineError.invalid("link-local address \(address) on network \(network) is not supported. Remove --link-local-ip (link_local_ips in Compose); the container keeps its ordinary address on the network, and --ip (ipv4_address) can fix that one")
        }
        for (key, value) in (endpoint.DriverOpts ?? [:]).sorted(by: { $0.key < $1.key }) where key.hasPrefix(prefix) {
            switch key {
            case prefix + "endpoint.ifname" where value == interface: break
            case prefix + "endpoint.ifname":
                throw EngineError.invalid("the interface name \(value) on network \(network) is not supported: interfaces are called eth0, eth1 and so on, first network first. Remove interface_name, and use that name where the container expects its own")
            case prefix + "endpoint.sysctls":
                throw EngineError.invalid("sysctls for one interface (\(value)) are not supported. Remove the option and use --sysctl (sysctls in Compose), which sets them for the whole container")
            default: throw EngineError.invalid("the option \(key) on network \(network) is not supported. Remove it; the container then joins the network without it")
            }
        }
    }

    /// The order a container joins its networks at start: its own first, then by `gw_priority`, then by name.
    static func order(_ endpoints: [String: EndpointRecord], primary: String) -> [String] {
        endpoints.sorted { a, b in
            if (a.key == primary) != (b.key == primary) { return a.key == primary }
            let (first, second) = (a.value.gwPriority ?? 0, b.value.gwPriority ?? 0)
            return first == second ? a.key < b.key : first > second
        }.map(\.key)
    }

    /// The guest gives the default route to the first network in `order` that is not internal, so only the container's own
    /// network can stand in the way of a higher priority.
    static func validateGateway(_ order: [(network: String, priority: Int, isInternal: Bool)]) throws {
        let open = order.filter { !$0.isInternal }
        guard let current = open.first, let wanted = open.first(where: { $0.priority > current.priority }) else { return }
        throw EngineError.invalid("a gateway priority that moves the default route from network \(current.network) to \(wanted.network) is not supported. "
            + "Name \(wanted.network) first, or in Compose give it the highest priority instead of gw_priority")
    }
}

extension Engine {
    func validateGateway(_ endpoints: [String: EndpointRecord], primary: String) throws {
        try NetworkOptions.validateGateway(NetworkOptions.order(endpoints, primary: primary).map { name in
            (name, endpoints[name]?.gwPriority ?? 0, endpoints[name].flatMap { networks[$0.networkID] }?.isInternal ?? false)
        })
    }

    /// The address a published port listens on: the one it names, else the network's, else the one in the settings.
    func publishIP(_ requested: String, for c: ContainerRecord) -> String {
        guard requested.isEmpty, let n = networks.values.first(where: { $0.name == c.primaryNetwork }),
              let address = try? NetworkOptions.hostAddress(n.options) else { return Self.companyIP(settings.publishIP(requested)) }
        return Self.companyIP(address)
    }

    /// An address the company does not allow stays as it is here and is refused when the port opens.
    private static func companyIP(_ address: String) -> String { (try? CompanySettings.current.portAddress(address)) ?? address }

    /// Says which option an address came from when the Mac does not have it, as in a Compose file written for one server.
    func explainingHostBinding(_ error: Error, requested: String, for c: ContainerRecord) -> Error {
        guard case EngineError.portInUse(let reason) = error, requested.isEmpty, !reason.hasSuffix("already allocated"),
              let n = networks.values.first(where: { $0.name == c.primaryNetwork }), (try? NetworkOptions.hostAddress(n.options)) != nil else { return error }
        return EngineError.portInUse("\(reason). The address comes from the option host_binding_ipv4 of network \(n.name)")
    }
}
