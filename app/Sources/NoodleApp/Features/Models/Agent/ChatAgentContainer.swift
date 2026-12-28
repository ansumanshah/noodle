import Foundation
import NoodleCore

/// The container the agent's steps run in. Tests use a fake; the app uses Noodle's engine through its Docker socket.
protocol ChatAgentContainer: Sendable {
    /// Whether the toolchain's image is on this Mac.
    func has(_ toolchain: ChatAgentToolchain) async throws -> Bool
    func download(_ toolchain: ChatAgentToolchain) async throws
    /// Creates and starts a container with `work` bound at `/work`. Returns its id.
    func start(work: URL, setup: ChatAgentSetup, session: String) async throws -> String
    func exec(_ id: String, argv: [String], timeout: Double) async throws -> ContainerExecResult
    func remove(_ id: String) async throws
    /// Removes agent containers left by an earlier run of the app (a crash or a force quit).
    func sweep() async
}

/// The real one, on the engine's Docker API. Only the copy is mounted; never the live folder, home or the socket.
struct DockerChatAgentContainer: ChatAgentContainer {
    static let label = "dev.getnoodle.chat-agent"
    let api: DockerAPI

    init(socket: String = NoodlePaths.resolve().socket.path) { api = DockerAPI(path: socket) }

    /// The create body. Public for tests: what is mounted and which network are the safety story.
    static func createBody(work: URL, setup: ChatAgentSetup, session: String) -> [String: Any] {
        var labels = [label: session]
        // An empty egress policy means the guest drops every packet; `none` already has no interface, this is the second lock.
        if !setup.internet { labels[GuestEgressRule.label] = "" }
        return [
            "Image": setup.toolchain.image,
            "Env": setup.toolchain.environment,
            "Cmd": ["sh", "-c", "trap 'exit 0' TERM; while :; do sleep 3600; done"],
            "WorkingDir": ChatAgentTools.root,
            "Labels": labels,
            "HostConfig": [
                "Binds": ["\(work.path):\(ChatAgentTools.root)"],
                "NetworkMode": setup.internet ? "bridge" : "none",
                "ReadonlyRootfs": true,
                // `exec`: Go runs the test programs it builds in /tmp. What is kept here counts against the memory below.
                "Tmpfs": ["/tmp": "rw,exec,size=\(setup.memoryGiB * 512)m", "/root": "rw,size=64m"],
                // Enough to edit files in the copy whatever owner they show; nothing else.
                "CapDrop": ["ALL"], "CapAdd": ["CHOWN", "DAC_OVERRIDE", "FOWNER"],
                "SecurityOpt": ["no-new-privileges"],
                "Memory": setup.bytes, "NanoCpus": 2_000_000_000, "PidsLimit": setup.toolchain == .basic ? 256 : 1024,
            ] as [String: Any],
        ]
    }

    func start(work: URL, setup: ChatAgentSetup, session: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: Self.createBody(work: work, setup: setup, session: session))
        let created = try await api.socket.request("POST", "/containers/create", body: body, contentType: "application/json", timeout: 30)
        guard created.status < 300, let object = try? JSONSerialization.jsonObject(with: created.body) as? [String: Any],
              let id = object["Id"] as? String else {
            throw HTTPFailure(status: created.status, message: DockerSocket.errorMessage(created.body))
        }
        do { try await api.start(id) } catch { try? await remove(id); throw error }
        return id
    }

    func has(_ toolchain: ChatAgentToolchain) async throws -> Bool {
        try await api.socket.request("GET", "/images/\(Self.escaped(toolchain.image))/json", timeout: 15).status == 200
    }

    private static func escaped(_ image: String) -> String { image.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? image }

    func download(_ toolchain: ChatAgentToolchain) async throws {
        let r = try await api.socket.request("POST", "/images/create?fromImage=\(Self.escaped(toolchain.image))", timeout: 600)
        if let reason = r.status < 300 ? Self.pullError(r.body) : DockerSocket.errorMessage(r.body) {
            throw HTTPFailure(status: r.status, message: String(localized: "\(toolchain.label) could not be downloaded: \(reason)"))
        }
    }

    /// A pull answers 200 and reports a failure in its progress lines.
    static func pullError(_ progress: Data) -> String? {
        progress.split(separator: UInt8(ascii: "\n")).lazy
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])?["error"] as? String }.first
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
