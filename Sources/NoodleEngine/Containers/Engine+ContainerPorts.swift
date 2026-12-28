import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    func bindPorts(_ c: inout ContainerRecord, endpoint: EndpointRecord?, in rt: GuestRuntime) throws {
        var wanted: [(key: String, binding: PortBinding)] = []
        for (key, binds) in c.hostConfig.PortBindings ?? [:] {
            for b in binds ?? [] { wanted.append((key, b)) }
        }
        if c.hostConfig.PublishAllPorts {
            for key in (c.config.ExposedPorts ?? [:]).keys where !(c.hostConfig.PortBindings ?? [:]).keys.contains(key) {
                wanted.append((key, PortBinding(HostIp: "", HostPort: "")))
            }
        }
        guard !wanted.isEmpty else { return }
        guard let endpoint, !endpoint.ip.isEmpty || endpoint.ip6 != nil else {
            if c.primaryNetwork == "host" || c.primaryNetwork == "none" { return }
            throw EngineError.internalError("cannot publish ports without a container address")
        }
        var created: [PortListener] = []
        c.ports = [:]
        let guestRef = rt.guest
        let opener: PortListener.Opener = { op, ip, port in
            try await guestRef.openStream(op, ["ip": .string(ip), "port": .int(Int64(port))], pipelined: op == StreamOp.relayTCP)
        }
        do {
            for (key, b) in wanted {
                guard let spec = PortSpec.parse(key) else { throw EngineError.invalid("invalid port specification: \"\(key)\"") }
                let cport = spec.port, proto = spec.proto
                guard proto == "tcp" || proto == "udp" else { continue }
                let hostPort = Int(b.HostPort.split(separator: "-").first.map(String.init) ?? "") ?? 0
                func publish(_ port: Int) throws -> [PortListener] {
                    try PortListener.publish(
                        .init(proto: proto, hostIP: publishIP(b.HostIp, for: c), hostPort: port, containerPort: cport),
                        endpoint: endpoint, opener: opener) { created.append($0) }
                }
                let bound: [PortListener]
                do {
                    bound = try publish(hostPort)
                } catch EngineError.portInUse(let reason) where hostPort != 0 && reason.hasSuffix("already allocated")
                    && movesTakenPorts(c) {
                    // HostConfig keeps the asked port and NetworkSettings shows the real one, as for any random port.
                    bound = try publish(0)
                } catch { throw explainingHostBinding(error, requested: b.HostIp, for: c) }
                for l in bound { c.ports[key, default: []].append(PortBinding(HostIp: l.hostIP, HostPort: String(l.hostPort))) }
            }
        } catch {
            for l in created { l.stop() }
            c.ports = [:]
            throw error
        }
        listeners[c.id] = created
    }

    /// A Compose container of a repository that ran `noodle stacks isolate --remap-ports` (ADR 0034).
    private func movesTakenPorts(_ c: ContainerRecord) -> Bool {
        c.config.Labels?["com.docker.compose.project.working_dir"].flatMap(GitCheckout.init(directory:))?.movesTakenPorts == true
    }
}
