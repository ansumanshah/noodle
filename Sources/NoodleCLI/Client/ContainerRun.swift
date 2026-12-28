import Foundation

/// What `container run` and `container_run` may ask for. There is deliberately no field for a mount, privileged
/// mode, the host network or a capability.
struct RunSpec: Equatable, Sendable {
    struct Port: Equatable, Sendable {
        /// Nil asks the engine for a free port.
        let host: Int?
        let container: Int

        /// `[HOST_PORT:]CONTAINER_PORT`. An address is refused: ports are only published on 127.0.0.1.
        static func parse(_ text: String) throws -> Port {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { part -> Int? in
                part.allSatisfy(\.isNumber) ? Int(part).flatMap { (1...65_535).contains($0) ? $0 : nil } : nil
            }
            guard (1...2).contains(parts.count), parts.allSatisfy({ $0 != nil }), let container = parts.last ?? nil else {
                throw CLIError.usage("a port is CONTAINER_PORT or HOST_PORT:CONTAINER_PORT (published on 127.0.0.1), not \(text)")
            }
            return Port(host: parts.count == 2 ? parts[0] : nil, container: container)
        }
    }

    static let defaultWait = 60

    var image: String
    var name: String?
    var ports: [Port] = []
    var env: [String] = []
    var memoryMB: Int?
    var command: [String] = []
    /// Seconds to wait for the ports or the health check; 0 does not wait.
    var wait = RunSpec.defaultWait

    static func environment(_ pair: String) throws -> String {
        // A bare name would copy a value from this Mac's environment with docker; here it is refused.
        guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex else {
            throw CLIError.usage("an environment entry is NAME=VALUE, not \(pair)")
        }
        return pair
    }

    /// The body of `POST /containers/create`.
    func createBody(agent: Bool) -> [String: Any] {
        var bindings: [String: [[String: String]]] = [:]
        for port in ports {
            bindings["\(port.container)/tcp", default: []].append(["HostIp": "127.0.0.1", "HostPort": port.host.map(String.init) ?? ""])
        }
        var host: [String: Any] = ["PortBindings": bindings]
        if let memoryMB { host["Memory"] = memoryMB * 1_048_576 }
        var body: [String: Any] = ["Image": image, "Env": env, "HostConfig": host,
                                   "ExposedPorts": bindings.mapValues { _ in [String: String]() }]
        if !command.isEmpty { body["Cmd"] = command }
        if agent { body["Labels"] = [ContainerEngine.agentLabel: "1"] }
        return body
    }
}

extension ContainerEngine {
    /// Pulls, creates, starts and waits. A start that fails or is stopped leaves no container behind.
    func run(_ spec: RunSpec, progress: @escaping (String) -> Void) throws -> ContainerInfo {
        try ensureImage(spec.image, progress: progress)
        let query = spec.name.map { "?name=" + podEscape($0) } ?? ""
        let reply = try call("POST", "/containers/create" + query, json: spec.createBody(agent: agent))
        guard let id = (try JSONSerialization.jsonObject(with: reply.body) as? [String: Any])?["Id"] as? String else {
            throw CLIError("unexpected create reply from the Noodle engine")
        }
        // Ctrl-C, or an MCP client that went away: nobody would know about the container.
        let signals = StopSignals { number in
            _ = try? call("DELETE", "/containers/\(id)?force=1&v=1")
            _exit(128 + number)
        }
        defer { signals.restore() }
        do {
            try start(id)
            return try waitUntilReady(id, spec: spec)
        } catch {
            _ = try? call("DELETE", "/containers/\(id)?force=1&v=1")
            throw error
        }
    }

    /// Ready when every published port has a listener inside the container, or the health check passes. A connection
    /// from the Mac proves nothing: Noodle's forwarder accepts it before the server in the container is up.
    private func waitUntilReady(_ id: String, spec: RunSpec) throws -> ContainerInfo {
        let began = Date()
        while true {
            try Task.checkCancellation()
            let info = try inspect(id)
            if spec.wait == 0 { return info }
            guard info.running else {
                throw CLIError("the container exited with code \(info.exitCode) before it was ready." + lastLines(id))
            }
            let elapsed = Date().timeIntervalSince(began)
            var waiting: [Int] = []
            if info.health == "healthy" { return info }
            if !spec.ports.isEmpty {
                let listening = listeningPorts(id)
                waiting = spec.ports.map(\.container).filter { !listening.contains($0) }
                if waiting.isEmpty { return info }
            } else if info.health == nil, elapsed >= 0.5 {
                // Nothing to probe: still running after a moment is as ready as it gets.
                return info
            }
            if elapsed >= Double(spec.wait) {
                let what = waiting.isEmpty ? "the health check has not passed"
                    : "nothing in it listens on port \(waiting.map(String.init).joined(separator: ", ")) beyond its own localhost"
                throw CLIError("\(what) after \(spec.wait) s." + lastLines(id))
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// TCP ports a server in the container listens on and the forwarder can reach, so not loopback ones.
    private func listeningPorts(_ id: String) -> Set<Int> {
        guard let rows = try? array("/containers/\(id)/noodle/ports") else { return [] }
        return Set(rows.compactMap { row in
            guard row["protocol"] as? String == "tcp", let address = row["address"] as? String,
                  !Self.isLoopback(address) else { return nil }
            return row["port"] as? Int
        })
    }

    /// The guest writes IPv6 in full, and a dual-stack server on 127.0.0.1 shows up as ::ffff:127.0.0.1.
    static func isLoopback(_ address: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, address, &four) == 1 { return withUnsafeBytes(of: four) { $0[0] == 127 } }
        guard inet_pton(AF_INET6, address, &six) == 1 else { return false }
        return withUnsafeBytes(of: six) { bytes in
            guard bytes[0..<10].allSatisfy({ $0 == 0 }) else { return false }
            return bytes[10] == 0xFF && bytes[11] == 0xFF ? bytes[12] == 127 : bytes[10..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        }
    }

    private func lastLines(_ id: String) -> String {
        var tail = TailBuffer(limit: 4_000)
        try? logs(id, tail: 20) { _, data in tail.append(data) }
        let text = tail.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? " It printed nothing." : " Its last log lines:\n" + text
    }
}
