import Foundation
import NoodleCore

/// Docker's root options that pick an endpoint, and the command that follows them.
private struct DockerRootOptions {
    var context: String?
    var host: String?
    var config = dockerConfigDirectory.path
    var command: [String] = []

    /// Nil when a root option that needs a value comes last.
    init?(original: [String]) {
        var index = 0
        while index < original.count {
            let argument = original[index]
            if ["-c", "--context", "-H", "--host", "--config"].contains(argument) {
                guard index + 1 < original.count else { return nil }
                index += 1
                switch argument {
                case "--config": config = original[index]
                case "-c", "--context": context = original[index]
                default: host = original[index]
                }
            } else if let value = Self.value(of: argument, prefix: "--context=") {
                context = value
            } else if let value = Self.value(of: argument, prefix: "--host=") {
                host = value
            } else if let value = Self.value(of: argument, prefix: "--config=") {
                config = value
            } else if argument.hasPrefix("-H"), argument.count > 2 {
                host = String(argument.dropFirst(2))
            } else if argument == "-D" || argument == "--debug" {
                /* unrelated Docker root option */
            } else {
                break
            }
            index += 1
        }
        command = Array(original.dropFirst(index))
    }

    private static func value(of argument: String, prefix: String) -> String? {
        argument.hasPrefix(prefix) ? String(argument.dropFirst(prefix.count)) : nil
    }
}

/// The Docker host the caller selected: a flag, the environment, or the current context. Nil when it cannot be told.
private func selectedDockerHost(_ options: DockerRootOptions) -> String? {
    var context = options.context ?? env["DOCKER_CONTEXT"].flatMap { $0.isEmpty ? nil : $0 }
    var host = options.host ?? env["DOCKER_HOST"].flatMap { $0.isEmpty ? nil : $0 }
    if context == nil && host == nil {
        let file = URL(fileURLWithPath: options.config).appendingPathComponent("config.json")
        if let bytes = try? Data(contentsOf: file), let state = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
            context = state["currentContext"] as? String
        }
    }
    if let selected = context, !selected.isEmpty {
        guard let docker = discoveredDocker() else { return nil }
        let result = run(docker, ["--config", options.config, "context", "inspect", selected, "--format", "{{json .Endpoints.docker.Host}}"])
        guard result.code == 0, let bytes = result.out.data(using: .utf8),
              let endpoint = try? JSONDecoder().decode(String.self, from: bytes) else { return nil }
        host = endpoint
    }
    return host
}

/// Select the caller's Docker endpoint without changing any Docker or model context on disk.
func prepareModelToolEnvironment(original: [String]) {
    guard (env["MODEL_RUNNER_HOST"] ?? "").isEmpty, let options = DockerRootOptions(original: original) else { return }
    var command = options.command
    if command.first == "model" { command.removeFirst() }
    if command.isEmpty || command.contains("--help") || ["version", "help", "context"].contains(command.first ?? "") { return }
    let contexts = URL(fileURLWithPath: options.config).appendingPathComponent("model/contexts.json")
    if let bytes = try? Data(contentsOf: contexts),
       let state = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
       let active = state["current"] as? String, !active.isEmpty, active != "default" { return }

    guard let host = selectedDockerHost(options), host.hasPrefix("unix://") else { return }
    let selectedSocket = String(host.dropFirst(7))
    let client = DockerHTTP(socketPath: selectedSocket)
    let reply: HTTPReply
    do {
        reply = try client.request("GET", "/noodle/model-runner/connection")
    } catch {
        if selectedSocket == socketPath { die("cannot reach Noodle's model endpoint; start noodled before running docker model") }
        return
    }
    guard reply.status == 200 else {
        let info = try? client.request("GET", "/info")
        let identity = info.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
        if selectedSocket == socketPath || identity?["OperatingSystem"] as? String == "Noodle" {
            die("Noodle's model endpoint is unavailable; update the daemon and retry")
        }
        return
    }
    guard let connection = try? JSONDecoder().decode(ModelRunnerConnection.self, from: reply.body),
          let endpoint = URLComponents(string: connection.host), endpoint.scheme == "http", endpoint.host == "host.docker.internal",
          let port = endpoint.port, connection.proxy == "http://127.0.0.1:\(port)", endpoint.path.hasPrefix("/model-runner/") else {
        die("Noodle returned an invalid Model Runner connection")
    }
    for (name, value) in connection.environment { setenv(name, value, 1) }
    // Go refuses HTTP_PROXY in CGI environments. This process is a local CLI, not a CGI handler.
    unsetenv("REQUEST_METHOD")
}
