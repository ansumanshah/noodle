import Foundation
import NoodleCore

/// The container the agent's steps run in. Tests use a fake; the app uses Noodle's engine through its Docker socket.
protocol ChatAgentContainer: Sendable {
    /// Creates and starts a container with `work` bound at `/work`. Returns its id.
    func start(work: URL, internet: Bool, session: String) async throws -> String
    func exec(_ id: String, argv: [String], timeout: Double) async throws -> ContainerExecResult
    func remove(_ id: String) async throws
    /// Removes agent containers left by an earlier run of the app (a crash or a force quit).
    func sweep() async
}

/// The real one, on the engine's Docker API. Only the copy is mounted; never the live folder, home or the socket.
struct DockerChatAgentContainer: ChatAgentContainer {
    static let image = "docker.io/library/alpine:3.22@sha256:2e0b81d60597f449baa56dc25d355367869d2dca4cd57e866f1e2b52af3eb55f"
    static let label = "dev.getnoodle.chat-agent"
    let api: DockerAPI

    init(socket: String = NoodlePaths.resolve().socket.path) { api = DockerAPI(path: socket) }

    /// The create body. Public for tests: what is mounted and which network are the safety story.
    static func createBody(work: URL, internet: Bool, session: String) -> [String: Any] {
        var labels = [label: session]
        // An empty egress policy means the guest drops every packet; `none` already has no interface, this is the second lock.
        if !internet { labels[GuestEgressRule.label] = "" }
        return [
            "Image": image,
            "Cmd": ["sh", "-c", "trap 'exit 0' TERM; while :; do sleep 3600; done"],
            "WorkingDir": ChatAgentTools.root,
            "Labels": labels,
            "HostConfig": [
                "Binds": ["\(work.path):\(ChatAgentTools.root)"],
                "NetworkMode": internet ? "bridge" : "none",
                "ReadonlyRootfs": true,
                "Tmpfs": ["/tmp": "rw,size=256m", "/root": "rw,size=64m"],
                // Enough to edit files in the copy whatever owner they show; nothing else.
                "CapDrop": ["ALL"], "CapAdd": ["CHOWN", "DAC_OVERRIDE", "FOWNER"],
                "SecurityOpt": ["no-new-privileges"],
                "Memory": 1 << 30, "NanoCpus": 2_000_000_000, "PidsLimit": 256,
            ] as [String: Any],
        ]
    }

    func start(work: URL, internet: Bool, session: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: Self.createBody(work: work, internet: internet, session: session))
        var created = try await api.socket.request("POST", "/containers/create", body: body, contentType: "application/json", timeout: 30)
        if created.status == 404 {
            try await pull()
            created = try await api.socket.request("POST", "/containers/create", body: body, contentType: "application/json", timeout: 30)
        }
        guard created.status < 300, let object = try? JSONSerialization.jsonObject(with: created.body) as? [String: Any],
              let id = object["Id"] as? String else {
            throw HTTPFailure(status: created.status, message: DockerSocket.errorMessage(created.body))
        }
        do { try await api.start(id) } catch { try? await remove(id); throw error }
        return id
    }

    private func pull() async throws {
        let target = Self.image.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? Self.image
        let r = try await api.socket.request("POST", "/images/create?fromImage=\(target)", timeout: 300)
        let text = String(decoding: r.body, as: UTF8.self)
        guard r.status < 300, !text.contains("\"error\"") else {
            throw HTTPFailure(status: r.status, message: String(localized: "Could not download the agent image (Alpine Linux)."))
        }
    }

    /// Like `DockerAPI.exec`, but keeps the bytes as they came: no newline added per line, carriage returns kept,
    /// long lines not split, so `read_file` and write diffs see the real file.
    func exec(_ id: String, argv: [String], timeout: Double) async throws -> ContainerExecResult {
        let create = try JSONSerialization.data(withJSONObject: ["Cmd": argv, "AttachStdout": true, "AttachStderr": true, "Tty": false] as [String: Any])
        let r = try await api.socket.request("POST", "/containers/\(id)/exec", body: create, contentType: "application/json", timeout: 15)
        guard r.status < 300, let execID = (try? JSONSerialization.jsonObject(with: r.body) as? [String: Any])?["Id"] as? String else {
            throw HTTPFailure(status: r.status, message: DockerSocket.errorMessage(r.body))
        }
        let start = try JSONSerialization.data(withJSONObject: ["Detach": false, "Tty": false])
        let s = try await api.socket.request("POST", "/exec/\(execID)/start", body: start, contentType: "application/json", timeout: timeout,
                                             upgrade: true, maxBody: DockerAPI.maxExecOutput + 1 << 16)
        guard s.status < 300 else { throw HTTPFailure(status: s.status, message: DockerSocket.errorMessage(s.body)) }
        let inspect = try? await api.socket.request("GET", "/exec/\(execID)/json", timeout: 5)
        let code = inspect.flatMap { (try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any])?["ExitCode"] as? Int }
        return ContainerExecResult(output: Self.frames(s.body), exitCode: code)
    }

    /// Joins the payloads of Docker's multiplexed frames (8-byte header, then bytes), stdout and stderr in order.
    static func frames(_ body: Data) -> String {
        var bytes = Data()
        var index = body.startIndex
        while body.endIndex - index >= 8 {
            let size = body[index + 4 ..< index + 8].reduce(0) { $0 << 8 | Int($1) }
            let end = min(index + 8 + size, body.endIndex)
            bytes.append(body[index + 8 ..< end])
            index = end
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func remove(_ id: String) async throws {
        let r = try await api.socket.request("DELETE", "/containers/\(id)?force=1&v=1", timeout: 60)
        guard r.status < 300 || r.status == 404 else { throw HTTPFailure(status: r.status, message: DockerSocket.errorMessage(r.body)) }
    }

    func sweep() async {
        let filter = #"{"label":["\#(Self.label)"]}"#.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let r = try? await api.socket.request("GET", "/containers/json?all=1&filters=\(filter)", timeout: 10),
              let list = try? JSONSerialization.jsonObject(with: r.body) as? [[String: Any]] else { return }
        for case let id as String in list.map({ $0["Id"] }) { try? await remove(id) }
    }
}
