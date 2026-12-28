import Foundation
import NoodleCore

// The one core behind `noodle container`, `noodle image` and the MCP container tools. It speaks the Docker Engine
// API on Noodle's socket and never runs the `docker` binary (ADR 0048).

struct ContainerEngine: Sendable {
    /// Put on every container an agent makes. Agents may only exec in and remove containers that carry it.
    static let agentLabel = agentContainerLabel

    let socketPath: String
    /// True for the MCP server: the label is added on create and required before exec and remove.
    var agent = false

    /// One request. A status outside 2xx and `ok` becomes the engine's own message.
    @discardableResult
    func call(_ method: String, _ path: String, json: Any? = nil, ok: Set<Int> = [],
              sink: ((Data) throws -> Void)? = nil) throws -> HTTPReply {
        var headers: [String: String] = [:]
        var body = RequestBody.none
        if let json {
            body = .data(try JSONSerialization.data(withJSONObject: json))
            headers["Content-Type"] = "application/json"
        }
        let reply: HTTPReply
        do {
            reply = try DockerHTTP(socketPath: socketPath).request(method, path, headers: headers, body: body, sink: sink)
        } catch let error as ImportError { throw CLIError(error.message, exitCode: error.exitCode) }
        guard (200..<300).contains(reply.status) || ok.contains(reply.status) else { throw Self.failure(reply.status, reply.body) }
        return reply
    }

    static func failure(_ status: Int, _ body: Data) -> CLIError {
        let message = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String
            ?? String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return CLIError(message.isEmpty ? "the Noodle engine answered \(status)" : message)
    }

    func object(_ path: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: call("GET", path).body) as? [String: Any] else {
            throw CLIError("unexpected reply from the Noodle engine")
        }
        return object
    }

    func array(_ path: String) throws -> [[String: Any]] {
        guard let rows = try JSONSerialization.jsonObject(with: call("GET", path).body) as? [[String: Any]] else {
            throw CLIError("unexpected reply from the Noodle engine")
        }
        return rows
    }

    // MARK: - Containers

    func inspect(_ name: String) throws -> ContainerInfo {
        ContainerInfo(try object("/containers/\(podEscape(name))/json"))
    }

    /// The container by name, refused for an agent when an agent did not make it. Later calls use its full id,
    /// so a rename in between cannot point them at another container.
    func owned(_ name: String) throws -> ContainerInfo {
        let info = try inspect(name)
        guard !agent || info.labels[Self.agentLabel] != nil else {
            throw CLIError("\(info.name) was not made by these tools, so it is left alone. Only containers from container_run can be used here.")
        }
        return info
    }

    func list(all: Bool) throws -> [ContainerRow] {
        try array("/containers/json" + (all ? "?all=1" : "")).map(ContainerRow.init)
    }

    func start(_ name: String) throws { try call("POST", "/containers/\(podEscape(name))/start", ok: [304]) }
    func stop(_ name: String) throws { try call("POST", "/containers/\(podEscape(name))/stop", ok: [304]) }

    /// `volumes` also removes the anonymous volumes the image asked for, never named ones.
    func remove(_ name: String, force: Bool, volumes: Bool = false) throws {
        let id = try owned(name).id
        try call("DELETE", "/containers/\(id)?force=\(force ? 1 : 0)&v=\(volumes ? 1 : 0)")
    }

    /// Output of a container, one call per piece: stream 1 is stdout, 2 is stderr.
    func logs(_ name: String, tail: Int?, _ output: @escaping (UInt8, Data) throws -> Void) throws {
        let info = try inspect(name)
        var decoder = MuxDecoder()
        try call("GET", "/containers/\(info.id)/logs?stdout=1&stderr=1" + (tail.map { "&tail=\($0)" } ?? "")) { data in
            if info.tty { try output(1, data) } else { try decoder.feed(data, output) }
        }
    }

    // MARK: - Images

    func images() throws -> [[String: Any]] { try array("/images/json") }

    func removeImage(_ name: String) throws { try call("DELETE", "/images/\(urlEscape(name))") }

    /// Pulls the image when the engine does not have it. `progress` gets one line per layer step.
    func ensureImage(_ image: String, progress: @escaping (String) -> Void) throws {
        if try call("GET", "/images/\(urlEscape(image))/json", ok: [404]).status != 404 { return }
        var pending = Data(), seen = Set<String>(), failed: String?
        try call("POST", "/images/create?fromImage=\(podEscape(image))") { data in
            try Task.checkCancellation()
            pending.append(data)
            while let end = pending.firstIndex(of: 10) {
                let line = try? JSONSerialization.jsonObject(with: pending[pending.startIndex..<end]) as? [String: Any]
                pending = Data(pending[(end + 1)...])
                if let error = line?["error"] as? String { failed = error }
                guard let status = line?["status"] as? String else { continue }
                let text = [line?["id"] as? String, status].compactMap { $0 }.joined(separator: ": ")
                if seen.insert(text).inserted { progress(text) }
            }
        }
        if let failed { throw CLIError("could not pull \(image): \(failed)") }
    }
}
