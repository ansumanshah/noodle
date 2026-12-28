import Foundation

/// One published port: the container's and where it is reached on this Mac.
struct PublishedPort: Equatable, Sendable {
    let containerPort: Int
    let proto: String
    let address: String
    let hostPort: Int

    var text: String { "\(containerPort)/\(proto) at \(address.contains(":") ? "[\(address)]" : address):\(hostPort)" }
    var json: [String: Any] { ["containerPort": containerPort, "protocol": proto, "address": address, "hostPort": hostPort] }
}

/// What the core reads from `GET /containers/{id}/json`.
struct ContainerInfo {
    let id, name, status: String
    let running, tty: Bool
    let exitCode: Int
    let health: String?
    let labels: [String: String]
    let ports: [PublishedPort]

    init(_ object: [String: Any]) {
        let state = object["State"] as? [String: Any] ?? [:]
        let config = object["Config"] as? [String: Any] ?? [:]
        id = object["Id"] as? String ?? ""
        name = String((object["Name"] as? String ?? "").drop { $0 == "/" })
        status = state["Status"] as? String ?? "unknown"
        running = state["Running"] as? Bool ?? false
        exitCode = state["ExitCode"] as? Int ?? 0
        health = (state["Health"] as? [String: Any])?["Status"] as? String
        tty = config["Tty"] as? Bool ?? false
        labels = config["Labels"] as? [String: String] ?? [:]
        let bound = (object["NetworkSettings"] as? [String: Any])?["Ports"] as? [String: Any] ?? [:]
        ports = bound.flatMap { key, value -> [PublishedPort] in
            let parts = key.split(separator: "/")
            guard let port = parts.first.flatMap({ Int($0) }) else { return [] }
            return (value as? [[String: String]] ?? []).compactMap { binding in
                binding["HostPort"].flatMap { Int($0) }.map {
                    PublishedPort(containerPort: port, proto: parts.count > 1 ? String(parts[1]) : "tcp",
                                  address: binding["HostIp"] ?? "", hostPort: $0)
                }
            }
        }.sorted { ($0.containerPort, $0.hostPort) < ($1.containerPort, $1.hostPort) }
    }
}

/// One row of `GET /containers/json`. Environment values are not in it, so no listing can show them.
struct ContainerRow {
    let id, name, image, state, status: String
    let labels: [String: String]
    let ports: [PublishedPort]

    init(_ row: [String: Any]) {
        id = row["Id"] as? String ?? ""
        name = String(((row["Names"] as? [String])?.first ?? "").drop { $0 == "/" })
        image = row["Image"] as? String ?? ""
        state = row["State"] as? String ?? ""
        status = row["Status"] as? String ?? ""
        labels = row["Labels"] as? [String: String] ?? [:]
        ports = (row["Ports"] as? [[String: Any]] ?? []).compactMap { port in
            guard let inside = port["PrivatePort"] as? Int, let outside = port["PublicPort"] as? Int else { return nil }
            return PublishedPort(containerPort: inside, proto: port["Type"] as? String ?? "tcp",
                                 address: port["IP"] as? String ?? "", hostPort: outside)
        }.sorted { ($0.containerPort, $0.hostPort) < ($1.containerPort, $1.hostPort) }
    }

    var json: [String: Any] {
        ["id": id, "name": name, "image": image, "state": state, "status": status, "ports": ports.map(\.json)]
    }
    var line: String { [name, image, state, ports.map(\.text).joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: "  ") }
}
