import Foundation

private let containerUsage = """
usage: noodle container run IMAGE [--name N] [--port [HOST_PORT:]CONTAINER_PORT] [--env K=V]
       [--memory MB] [--wait SECONDS] [--json] [COMMAND...]
       noodle container list [--all] [--json]
       noodle container logs NAME [--tail N]
       noodle container start|stop NAME
       noodle container rm NAME [--yes]
       noodle container exec NAME [--env K=V] COMMAND...
"""

/// Positionals and flags, and the command after `--`.
struct ContainerArguments {
    var positionals: [String] = []
    var flags: [(name: String, value: String)] = []
    var command: [String] = []

    /// `valued` flags take the next argument; `switches` take none. Anything else starting with `-` is refused.
    /// With `takesCommand`, the first word after the target starts the command, as with `docker exec`, and `--` can be left out.
    init(_ args: [String], valued: Set<String> = [], switches: Set<String> = [], takesCommand: Bool = false) throws {
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" {
                command = Array(args[(index + 1)...])
                break
            } else if valued.contains(arg) {
                index += 1
                guard index < args.count, !args[index].isEmpty else { throw CLIError.usage("\(arg) requires a value") }
                flags.append((arg, args[index]))
            } else if switches.contains(arg) {
                flags.append((arg, ""))
            } else if arg.hasPrefix("-") {
                throw CLIError.usage("unknown flag: \(arg)")
            } else if takesCommand, positionals.count == 1 {
                command = Array(args[index...])
                break
            } else { positionals.append(arg) }
            index += 1
        }
    }

    func values(_ name: String) -> [String] { flags.filter { $0.name == name }.map(\.value) }
    func has(_ name: String) -> Bool { flags.contains { $0.name == name } }
    func number(_ name: String, minimum: Int) throws -> Int? {
        guard let text = values(name).last else { return nil }
        guard let number = Int(text), (minimum...1_000_000).contains(number) else { throw CLIError.usage("\(name) takes a whole number from \(minimum) to 1000000") }
        return number
    }

    /// The one positional argument, a container or image name.
    func target() throws -> String {
        guard positionals.count == 1, !positionals[0].isEmpty else { throw CLIError.usage(containerUsage) }
        return positionals[0]
    }
}

func runSpec(_ args: [String]) throws -> RunSpec {
    let parsed = try ContainerArguments(args, valued: ["--name", "--port", "--env", "--memory", "--wait"], switches: ["--json"], takesCommand: true)
    var spec = RunSpec(image: try parsed.target())
    spec.name = parsed.values("--name").last
    spec.ports = try parsed.values("--port").map(RunSpec.Port.parse)
    spec.env = try parsed.values("--env").map(RunSpec.environment)
    spec.memoryMB = try parsed.number("--memory", minimum: 1)
    spec.wait = try parsed.number("--wait", minimum: 0) ?? RunSpec.defaultWait
    spec.command = parsed.command
    return spec
}

/// `noodle container` apart from `edit` and `ports` (ADR 0048).
func cmdContainers(_ args: [String]) {
    let rest = Array(args.dropFirst())
    let engine = ContainerEngine(socketPath: socketPath)
    do {
        switch args.first {
        case "run": try containerRun(engine, rest)
        case "list": try containerList(engine, rest)
        case "logs":
            let parsed = try ContainerArguments(rest, valued: ["--tail"])
            try engine.logs(parsed.target(), tail: parsed.number("--tail", minimum: 0), writeStream)
        case "start", "stop":
            let name = try ContainerArguments(rest).target()
            if args[0] == "start" { try engine.start(name) } else { try engine.stop(name) }
            out(name)
        case "rm":
            let parsed = try ContainerArguments(rest, switches: yesFlags)
            let name = try parsed.target()
            let info = try engine.inspect(name)
            if info.running {
                confirmMachine(rest, without: "\(info.name) is running.", question: "\(info.name) is running. Remove it?",
                               declined: "cancelled")
            }
            try engine.remove(info.id, force: info.running)
            out(info.name)
        case "exec": try containerExec(engine, rest)
        default: usageDie(containerUsage + "\nFor other container commands, use docker --context noodle container.")
        }
    } catch { die(error) }
}

private func containerRun(_ engine: ContainerEngine, _ args: [String]) throws {
    let spec = try runSpec(args)
    let info = try engine.run(spec, progress: err)
    if jsonRequested {
        jsonOut(["schemaVersion": 1, "id": info.id, "name": info.name, "state": info.status, "ports": info.ports.map(\.json)])
    } else {
        out("\(info.name)  \(info.status)")
        for port in info.ports { out("  " + port.text) }
    }
}

private func containerList(_ engine: ContainerEngine, _ args: [String]) throws {
    let parsed = try ContainerArguments(args, switches: ["--all", "--json"])
    guard parsed.positionals.isEmpty, parsed.command.isEmpty else { throw CLIError.usage(containerUsage) }
    let rows = try engine.list(all: parsed.has("--all"))
    if parsed.has("--json") {
        jsonOut(["schemaVersion": 1, "containers": rows.map(\.json)])
    } else if rows.isEmpty {
        out(parsed.has("--all") ? "No containers." : "No running containers.")
    } else {
        for row in rows { out(row.line) }
    }
}

private func containerExec(_ engine: ContainerEngine, _ args: [String]) throws {
    let parsed = try ContainerArguments(args, valued: ["--env"], takesCommand: true)
    let name = try parsed.target()
    guard !parsed.command.isEmpty else { throw CLIError.usage("exec needs a command\n" + containerUsage) }
    let result = try engine.exec(name, command: parsed.command, env: parsed.values("--env").map(RunSpec.environment),
                                 input: isatty(STDIN_FILENO) == 0 ? .descriptor(STDIN_FILENO) : .none, output: writeStream)
    exit(Int32(result.exitCode ?? Int(ExitCode.failure)))
}

/// Container output to this process's own stdout and stderr, unbuffered and binary safe.
private func writeStream(_ stream: UInt8, _ data: Data) throws {
    guard ContainerEngine.writeAll(stream == 2 ? STDERR_FILENO : STDOUT_FILENO, data) else {
        throw CLIError("could not write the output")
    }
}
