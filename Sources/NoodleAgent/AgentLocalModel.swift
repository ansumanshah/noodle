import Foundation
import os

/// A run on a model of this Mac. Containers cannot reach the model server itself; Noodle's Model Runner lets them run a
/// model and nothing else, at an address whose path holds a secret. The proxy gets that secret over stdin, like an API key.
struct AgentLocalModel {
    static let host = "host.docker.internal"
    /// Bash and files. Every other tool only makes the instructions longer, and a local context holds about 32,000 tokens.
    static let tools = ["Bash", "Read", "Edit", "Write", "Glob", "Grep"]
    static let systemPrompt = """
    You are a coding agent working in /work. Do the task by calling tools. \
    Call one tool, wait for its result, then decide the next step. Never call several tools at once: your memory is small. \
    Read a file before you edit it. Change only what the task needs. Run the project's tests when there are any. \
    When the task is done, stop calling tools and say in one or two sentences what you changed.
    """

    let upstream: String
    let secret: AgentAPIKey
    /// The Mac's address as containers see it.
    let address: String

    /// What the model can hold at once, as it was loaded.
    let contextTokens: Int
    /// The first request takes about 4,000 tokens, so less than this ends after a file or two.
    static let leastContext = 16_384

    /// Loads `model` with the `noodle` command, which says why when it does not fit in memory. A loaded one is left alone.
    static func connect(_ model: String, noodle: String, image: String, docker: DockerCLI, stopped: () -> Bool) throws -> AgentLocalModel {
        struct Status: Decodable { var phase: String; var model: String?; var contextTokens: Int? }
        func status() throws -> Status {
            let (code, text) = try run(noodle, ["model", "status", "--json"], docker.environment, stopped)
            guard code == 0, let status = try? JSONDecoder().decode(Status.self, from: Data(text.utf8)) else { throw AgentError.docker("the model could not start: \(text)") }
            return status
        }
        var current = try status()
        if current.phase != "ready" || current.model != model {
            let (code, text) = try run(noodle, ["model", "serve", model], docker.environment, stopped)
            guard code == 0 else { throw AgentError.docker("the model could not start: \(text.replacingOccurrences(of: "noodle: ", with: ""))") }
            current = try status()
        }
        let context = current.contextTokens ?? 32_768
        guard context >= leastContext else {
            throw AgentError.docker("\(model) holds only \(context) tokens at once on this Mac, and a task needs \(leastContext). Choose another model.")
        }
        struct Connection: Decodable { var host: String }
        let connection = try JSONDecoder().decode(Connection.self, from: call("/noodle/model-runner/connection", docker: docker, stopped: stopped))
        guard let url = URL(string: connection.host), url.scheme == "http", url.host == host, let port = url.port,
              url.pathComponents.count == 3, url.pathComponents[1] == "model-runner" else {
            throw AgentError.docker("the engine did not say how containers reach its models")
        }
        let hosts = docker.run(["run", "--rm", "--network", "bridge", "--entrypoint", "cat", image, "/etc/hosts"])
        guard hosts.code == 0, let address = address(in: hosts.out) else { throw AgentError.docker("containers have no address for this Mac: \(hosts.out)") }
        return AgentLocalModel(upstream: "http://\(host):\(port)", secret: try AgentAPIKey(validating: url.pathComponents[2]), address: address, contextTokens: context)
    }

    static func address(in hosts: String) -> String? {
        for line in hosts.split(separator: "\n") {
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.dropFirst().contains(host), let ip = words.first, AgentRunConfig.isPrivateIPv4(ip) { return ip }
        }
        return nil
    }

    /// A command's exit code and its last lines. Loading a model can take minutes, so a cancelled run ends it.
    private static func run(_ executable: String, _ arguments: [String], _ environment: [String: String], _ stopped: () -> Bool) throws -> (Int32, String) {
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let process = try StreamingProcess(executable: executable, args: arguments, environment: environment, withInput: false) { line in
            lines.withLock { $0 = ($0 + [line]).suffix(20) }
        }
        while process.isRunning {
            if stopped() { process.terminate(); process.wait(); throw AgentError.docker("stopped while the model was loading") }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return (process.wait(), lines.withLock { $0.joined(separator: "\n") }.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// One request to the engine's socket. `-q` first: a personal curl configuration could change the reply.
    private static func call(_ path: String, docker: DockerCLI, stopped: () -> Bool) throws -> Data {
        let socket = (docker.environment["DOCKER_HOST"] ?? "").replacingOccurrences(of: "unix://", with: "")
        let (code, text) = try run("/usr/bin/curl", ["-q", "-sS", "--fail-with-body", "--max-time", "60", "--unix-socket", socket, "http://localhost" + path],
                                   docker.environment, stopped)
        guard code == 0 else { throw AgentError.docker("the engine did not say how containers reach its models: \(text)") }
        return Data(text.utf8)
    }
}
