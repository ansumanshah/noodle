import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    func buildSpec(_ c: ContainerRecord, primary: EndpointRecord?, net: NetworkRecord?) throws -> ContainerSpec {
        let hc = c.hostConfig, cfg = c.config
        var s = ContainerSpec()
        s.argv = (cfg.Entrypoint ?? []) + (cfg.Cmd ?? [])
        let links = try linkedContainers(c)
        var env = Self.linkEnv(links, of: c) + (cfg.Env ?? [])
        if !env.contains(where: { $0.hasPrefix("HOSTNAME=") }) { env.append("HOSTNAME=" + (cfg.Hostname.isEmpty ? c.shortID : cfg.Hostname)) }
        if cfg.Tty && !env.contains(where: { $0.hasPrefix("TERM=") }) { env.append("TERM=xterm") }
        s.env = env
        s.cwd = cfg.WorkingDir.isEmpty ? "/" : cfg.WorkingDir
        s.user = cfg.User.isEmpty ? "0:0" : cfg.User
        s.tty = cfg.Tty; s.stdin = cfg.OpenStdin
        s.hostname = cfg.Hostname.isEmpty ? c.shortID : cfg.Hostname
        s.domainname = cfg.Domainname
        s.readOnly = hc.ReadonlyRootfs; s.privileged = hc.Privileged
        s.capAdd = hc.CapAdd ?? []; s.capDrop = hc.CapDrop ?? []
        for opt in hc.SecurityOpt ?? [] {
            if Self.isUnconfined(opt) { s.seccomp = "unconfined" }
            if opt == "no-new-privileges" || opt == "no-new-privileges=true" || opt == "no-new-privileges:true" { s.noNewPrivs = true }
        }
        // Docker's rule: the init process is only for a container that has process 1 to itself.
        s.`init` = (hc.Init ?? false) && !hc.PidMode.hasPrefix("container:")
        s.groupAdd = hc.GroupAdd ?? []; s.oomScoreAdj = hc.OomScoreAdj
        try checkPidOwner(c)  // names can change owner between create and start
        if let owner = try pidOwner(hc) { s.pidMode = "container:" + owner }
        try applyLimits(&s, c)
        applyResources(&s, hc)
        try applyNetworkMode(&s, c, primary: primary, net: net)
        applyDNS(&s, c, net: net)
        s.hosts = hostsFile(s, c, primary: primary, links: links)
        s.mounts = c.guestMounts
        try applyEgress(&s, c)
        return s
    }

    /// `dev.getnoodle.egress` turns on the guest's per-container egress policy. It must not be removable from inside,
    /// so NET_ADMIN and privileged containers are refused, and it needs a namespace of the container's own. NET_RAW is
    /// always dropped: AF_PACKET frames go straight to the device and never pass the nftables output hook.
    private func applyEgress(_ s: inout ContainerSpec, _ c: ContainerRecord) throws {
        guard let raw = c.config.Labels?[GuestEgressRule.label] else { return }
        guard let rules = GuestEgressRule.parse(label: raw) else {
            throw EngineError.invalid("\(GuestEgressRule.label) takes up to \(GuestEgressRule.maxRules) entries like 10.0.0.2:443 or 10.0.0.0/8")
        }
        let caps = Set(s.capAdd.map { $0.uppercased().replacingOccurrences(of: "CAP_", with: "") })
        guard !s.privileged, !caps.contains("NET_ADMIN"), !caps.contains("NET_RAW"), !caps.contains("ALL") else {
            throw EngineError.invalid("\(GuestEgressRule.label) cannot be combined with --privileged, NET_ADMIN or NET_RAW")
        }
        let dropped = Set(s.capDrop.map { $0.uppercased().replacingOccurrences(of: "CAP_", with: "") })
        if !dropped.contains("ALL"), !dropped.contains("NET_RAW") { s.capDrop.append("NET_RAW") }
        guard s.networkMode == "bridge" || s.networkMode == "none" else {
            throw EngineError.invalid("\(GuestEgressRule.label) needs the container's own network namespace")
        }
        s.egress = rules
    }

    private func applyLimits(_ s: inout ContainerSpec, _ c: ContainerRecord) throws {
        let hc = c.hostConfig
        let limitNames: Set<String> = ["cpu", "fsize", "data", "stack", "core", "rss", "nproc", "nofile", "memlock", "as", "locks",
                                       "sigpending", "msgqueue", "nice", "rtprio", "rttime"]
        for limit in hc.Ulimits ?? [] {
            guard limitNames.contains(limit.Name), limit.Soft >= -1, limit.Hard >= -1,
                  limit.Hard == -1 || (limit.Soft != -1 && limit.Soft <= limit.Hard) else {
                throw EngineError.invalid("invalid ulimit: \(limit.Name)")
            }
            s.ulimits.append(GuestUlimit(name: limit.Name, soft: limit.Soft, hard: limit.Hard))
        }
        s.sysctls = hc.Sysctls ?? [:]
        for (key, value) in s.sysctls {
            guard Self.isNetSysctl(key, value: value), c.primaryNetwork != "host", !c.primaryNetwork.hasPrefix("container:") else {
                throw EngineError.invalid("unsupported sysctl or shared network namespace: \(key)")
            }
        }
    }

    private func applyResources(_ s: inout ContainerSpec, _ hc: HostConfig) {
        s.memory = hc.Memory
        s.cpus = hc.NanoCpus > 0 ? Double(hc.NanoCpus) / 1e9 : 0
        if hc.NanoCpus <= 0, hc.CpuQuota > 0 { s.cpuQuota = hc.CpuQuota; s.cpuPeriod = hc.CpuPeriod }
        s.memorySwap = hc.MemorySwap; s.memoryReservation = hc.MemoryReservation
        s.cpusetCpus = hc.CpusetCpus; s.cpusetMems = hc.CpusetMems
        s.cpuShares = hc.CpuShares; s.pidsLimit = hc.PidsLimit.map { max($0, 0) } ?? 0
        s.shmSize = hc.ShmSize > 0 ? hc.ShmSize : 67_108_864
    }

    private func applyNetworkMode(_ s: inout ContainerSpec, _ c: ContainerRecord, primary: EndpointRecord?, net: NetworkRecord?) throws {
        switch c.primaryNetwork {
        case "host": s.networkMode = "host"
        case "none" where c.hasNoNetwork: s.networkMode = "none"
        case let m where m.hasPrefix("container:"):
            let target = try resolveContainerID(String(m.dropFirst(10)))
            // Names can change owner between create and start.
            if let t = containers[target], Self.usesWorkload(t) != Self.usesWorkload(c) {
                throw EngineError.invalid("the network of container \(t.name) cannot be shared: privileged or unconfined containers and ordinary containers run in different VMs")
            }
            s.networkMode = "container:" + target
        default:
            s.networkMode = "bridge"
            if let e = primary, let n = net, !e.ip.isEmpty || e.ip6 != nil {
                s.network = GuestNetwork(name: n.name, ip: e.ip, gateway: n.gateway, prefix: IPv4Net(cidr: n.subnet)?.prefix ?? 0, mac: e.mac)
                if let ip6 = e.ip6 {
                    s.network?.ip6 = ip6; s.network?.gateway6 = n.gateway6
                    s.network?.prefix6 = n.subnet6.flatMap { IPv6Net(cidr: $0) }?.prefix
                }
            }
        }
    }

    private func applyDNS(_ s: inout ContainerSpec, _ c: ContainerRecord, net: NetworkRecord?) {
        let hc = c.hostConfig
        let customDNS = (hc.Dns ?? []).isEmpty ? nil : hc.Dns
        s.resolver = guestResolver(for: c)
        if s.resolver != nil || sharesEmbeddedResolver(c) {
            s.dns = [Self.embeddedResolver]
        } else {
            s.dns = customDNS ?? (net.map { [$0.gateway] } ?? [])
        }
        s.dnsSearch = hc.DnsSearch ?? []; s.dnsOptions = hc.DnsOptions ?? []
    }

    func hostsFile(_ s: ContainerSpec, _ c: ContainerRecord, primary: EndpointRecord?, links: [(target: ContainerRecord, alias: String)]) -> [String] {
        var hosts = ["127.0.0.1 localhost", "::1 localhost ip6-localhost ip6-loopback"]
        if let e = primary, !e.ip.isEmpty {
            hosts.append(s.domainname.isEmpty ? "\(e.ip) \(s.hostname)" : "\(e.ip) \(s.hostname).\(s.domainname) \(s.hostname)")
        }
        if let ip6 = primary?.ip6 {
            hosts.append(s.domainname.isEmpty ? "\(ip6) \(s.hostname)" : "\(ip6) \(s.hostname).\(s.domainname) \(s.hostname)")
        }
        hosts += Self.linkHosts(links)
        var sawHostGateway = false
        // Only the main VM has the relay that answers at the models' address.
        var needsModels = settings.hostLoopback && !c.hasNoNetwork && !Self.usesWorkload(c)
        for h in c.hostConfig.ExtraHosts ?? [] {
            guard let line = Self.hostsLine(extraHost: h) else { continue }
            if h.hasPrefix("host.docker.internal:") { sawHostGateway = true }
            if h.hasPrefix(HostLoopback.modelsName + ":") {
                // Docker's guide for Linux maps the name to host-gateway. That is this Mac, so it means the same address here.
                if needsModels, h.hasSuffix(":host-gateway") { continue }
                needsModels = false
            }
            hosts.append(line)
        }
        // `host-gateway` is resolved by the agent to the VM's default gateway, i.e. the Mac.
        // A --network none container cannot reach it, and leaving the name out lets it start before the VM has a lease.
        if !sawHostGateway, !c.hasNoNetwork { hosts.append("host-gateway host.docker.internal") }
        if needsModels { hosts.append("\(HostLoopback.modelsAddress) \(HostLoopback.modelsName)") }
        return hosts
    }
}
