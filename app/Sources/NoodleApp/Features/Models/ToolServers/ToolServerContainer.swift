import Foundation
import NoodleCore

/// Runs tool servers. Tests use a fake; the app uses Noodle's engine through its Docker socket.
protocol ToolServerRunner: Sendable {
    /// The image and the packages are still there.
    func isDownloaded(_ server: ToolServer) async throws -> Bool
    /// Downloads the image and the packages. Says what it is doing through `progress`.
    func download(_ server: ToolServer, progress: @escaping @Sendable (String) -> Void) async throws
    /// Starts the container and returns its input and output. Lines it prints as errors go to `log`.
    func start(_ server: ToolServer, values: [String: String], log: @escaping @Sendable (String) -> Void) async throws -> any MCPTransport
    /// Ends everything that runs for this server, downloads included.
    func removeContainers(_ server: ToolServer) async
    /// Deletes what a removed server leaves: its containers and its package volume.
    func forget(_ server: ToolServer) async
}

struct DockerToolServerRunner: ToolServerRunner {
    let api: DockerAPI
    var resolve: @Sendable (String) -> [String] = ToolServerNetwork.addresses

    init(socket: String = NoodlePaths.resolve().socket.path) { api = DockerAPI(path: socket) }

    /// What the container is made with. Internal for tests: the network, the mounts and the caps are the safety story.
    static func createBody(_ server: ToolServer, command: [String], values: [String: String], plan: ToolServerNetwork.Plan, attached: Bool) -> [String: Any] {
        var environment = values
        var binds = server.mounts.map { "\($0.source):\($0.target)" + ($0.writable ? "" : ":ro") }
        if server.source != .image {
            binds.append("\(server.volume):/noodle")
            environment.merge(["HOME": "/noodle/home", "NPM_CONFIG_CACHE": "/noodle/npm", "NPM_CONFIG_UPDATE_NOTIFIER": "false",
                               "UV_CACHE_DIR": "/noodle/uv", "UV_PYTHON_INSTALL_DIR": "/noodle/python", "UV_LINK_MODE": "copy"]) { own, _ in own }
            // The packages are there already. Without this both tools ask their registry first, and wait for a network they do not have.
            if attached { environment.merge(["NPM_CONFIG_PREFER_OFFLINE": "true", "UV_OFFLINE": "1"]) { own, _ in own } }
        }
        var host: [String: Any] = [
            "Binds": binds, "NetworkMode": plan.mode, "AutoRemove": true, "Init": true,
            "CapDrop": ["ALL"], "SecurityOpt": ["no-new-privileges"],
            "Memory": 1 << 30, "NanoCpus": 2_000_000_000, "PidsLimit": 512,
        ]
        if !plan.hosts.isEmpty { host["ExtraHosts"] = plan.hosts }
        if !plan.dns.isEmpty { host["Dns"] = plan.dns }
        var body: [String: Any] = [
            "Image": server.image,
            "Env": environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" },
            "Labels": [ToolServerNetwork.label: server.id.uuidString, GuestEgressRule.label: plan.egress],
            // The container ends when its input closes, so nothing is left running after a crash of the app.
            "OpenStdin": attached, "StdinOnce": attached, "AttachStdin": attached, "AttachStdout": true, "AttachStderr": true, "Tty": false,
            "HostConfig": host,
        ]
        if !command.isEmpty { body["Cmd"] = command }
        if let entrypoint = server.entrypoint { body["Entrypoint"] = [entrypoint] }
        return body
    }

    func isDownloaded(_ server: ToolServer) async throws -> Bool {
        guard try await api.socket.request("GET", "/images/\(Self.escaped(server.image))/json").status < 300 else { return false }
        if server.source == .image { return true }
        return try await api.socket.request("GET", "/volumes/\(server.volume)").status < 300
    }

    func download(_ server: ToolServer, progress: @escaping @Sendable (String) -> Void) async throws {
        if try await api.socket.request("GET", "/images/\(Self.escaped(server.image))/json").status == 404 {
            progress(String(localized: "Downloading \(server.image)…"))
            try await pull(server.image)
        }
        guard let command = ToolServerCommand.download(server) else { return }
        progress(String(localized: "Downloading the package…"))
        // Install scripts run here, so this step gets no folders and no keys: only the internet and an empty volume. A server that
        // ran before may have written your files into the old one, so that is deleted first.
        await removeContainers(server)
        let cleared = try await api.socket.request("DELETE", "/volumes/\(server.volume)?force=1", timeout: 30)
        guard cleared.status < 300 || cleared.status == 404 else {
            throw HTTPFailure(status: cleared.status, message: DockerSocket.errorMessage(cleared.body))
        }
        var bare = server
        bare.mounts = []
        let plan = try ToolServerNetwork.plan(.internet)
        let lines = LineLog()
        let pipe = try await launch(bare, command: command, values: [:], plan: plan, attached: false)
        let limit = Duration.seconds(300), began = ContinuousClock.now
        let deadline = Task { try await Task.sleep(for: limit); pipe.stream.close() }
        var failure: Error?, code: Int?
        do {
            while let frame = try await pipe.receive() { lines.add(frame.payload) }
            if began.duration(to: .now) < limit {
                let ended = try await api.socket.request("POST", "/containers/\(pipe.id)/wait", timeout: 20)
                code = (try? JSONSerialization.jsonObject(with: ended.body) as? [String: Any])?["StatusCode"] as? Int
            }
        } catch { failure = error }
        deadline.cancel()
        pipe.stream.close()
        await api.discardContainer(pipe.id)
        try Task.checkCancellation()
        guard began.duration(to: .now) < limit else {
            throw ToolServerProblem(String(localized: "The package took more than 5 minutes to download, so Noodle stopped it.") + "\n" + lines.last(8))
        }
        if let failure { throw failure }
        guard code == 0 else {
            throw ToolServerProblem(String(localized: "The package could not be downloaded.") + "\n" + lines.last(8))
        }
    }

    func start(_ server: ToolServer, values: [String: String], log: @escaping @Sendable (String) -> Void) async throws -> any MCPTransport {
        let plan = try ToolServerNetwork.plan(server.network, resolve: resolve)
        let pipe = try await launch(server, command: ToolServerCommand.start(server), values: values, plan: plan, attached: true)
        return ToolServerPipe(pipe, api: api, log: log)
    }

    /// Creates, attaches, then starts, so not even the first line is missed.
    private func launch(_ server: ToolServer, command: [String], values: [String: String], plan: ToolServerNetwork.Plan, attached: Bool) async throws -> AttachedContainer {
        if plan.mode == ToolServerNetwork.name { try await makeNetwork() }
        var object = Self.createBody(server, command: command, values: values, plan: plan, attached: attached)
        // The download is waited for and removed here; `AutoRemove` could take it away before its exit code is read.
        if !attached, var host = object["HostConfig"] as? [String: Any] { host["AutoRemove"] = false; object["HostConfig"] = host }
        let body = try JSONSerialization.data(withJSONObject: object)
        let name = "\(server.volume)-\(UUID().uuidString.prefix(6).lowercased())"
        do {
            let created = try await api.socket.request("POST", "/containers/create?name=\(name)", body: body, timeout: 30)
            guard created.status < 300, let id = (try? JSONSerialization.jsonObject(with: created.body) as? [String: Any])?["Id"] as? String else {
                throw HTTPFailure(status: created.status, message: DockerSocket.errorMessage(created.body))
            }
            let stream = try await api.socket.duplex("/containers/\(id)/attach?stream=1&stdin=\(attached ? 1 : 0)&stdout=1&stderr=1")
            do { try await api.start(id) } catch { stream.close(); throw error }
            return AttachedContainer(id: id, stream: stream)
        } catch {
            // By name: a create that was cancelled may have made the container without saying its id.
            await api.discardContainer(name)
            throw error
        }
    }

    private func makeNetwork() async throws {
        guard try await api.socket.request("GET", "/networks/\(ToolServerNetwork.name)").status == 404 else { return }
        let body = try JSONSerialization.data(withJSONObject: ["Name": ToolServerNetwork.name, "Driver": "bridge",
                                                               "Labels": [ToolServerNetwork.label: ""]] as [String: Any])
        let made = try await api.socket.request("POST", "/networks/create", body: body)
        guard made.status < 300 || made.status == 409 else { throw HTTPFailure(status: made.status, message: DockerSocket.errorMessage(made.body)) }
    }

    private func pull(_ image: String) async throws {
        let answer = try await api.socket.request("POST", "/images/create?fromImage=\(Self.escaped(image))", timeout: 900)
        let text = String(decoding: answer.body, as: UTF8.self)
        guard answer.status < 300, !text.contains("\"error\"") else {
            throw ToolServerProblem(String(localized: "Could not download the image \(image)."))
        }
    }

    func removeContainers(_ server: ToolServer) async {
        let filter = Self.escaped(#"{"label":["\#(ToolServerNetwork.label)=\#(server.id.uuidString)"]}"#)
        if let answer = try? await api.socket.request("GET", "/containers/json?all=1&filters=\(filter)", timeout: 10),
           let list = try? JSONSerialization.jsonObject(with: answer.body) as? [[String: Any]] {
            for case let id as String in list.map({ $0["Id"] }) { await api.discardContainer(id) }
        }
    }

    func forget(_ server: ToolServer) async {
        await removeContainers(server)
        if server.source != .image { _ = try? await api.socket.request("DELETE", "/volumes/\(server.volume)?force=1", timeout: 30) }
    }

    private static func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text }
}

extension DockerAPI {
    /// Removes a container even when the task that asks was cancelled: that is when most of these run.
    func discardContainer(_ container: String) async {
        let socket = socket
        await Task.detached { _ = try? await socket.request("DELETE", "/containers/\(container)?force=1", timeout: 30) }.value
    }
}
