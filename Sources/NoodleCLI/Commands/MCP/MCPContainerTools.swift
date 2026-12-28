import Foundation
import NoodleModels

/// `container_*` MCP tools (ADR 0048), served only by `noodle mcp --containers`. The limits live in `ContainerEngine`
/// and `RunSpec`, which have no way to mount a folder or raise privileges, and unknown arguments are refused here.
struct MCPContainerTools: Sendable {
    let engine: ContainerEngine

    init(socketPath: String) { engine = ContainerEngine(socketPath: socketPath, agent: true) }

    static let execLimit = 60, maximumLimit = 600

    static func handles(_ name: String) -> Bool { name.hasPrefix("container_") }

    func call(_ name: String, _ arguments: [String: Any]) throws -> [[String: Any]] {
        let properties = (Self.tools.first { $0["name"] as? String == name }?["inputSchema"] as? [String: Any])?["properties"]
        let allowed = Set((properties as? [String: Any] ?? [:]).keys)
        let unknown = arguments.keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw ModelToolError("\(name) has no argument \(unknown.joined(separator: ", ")). It takes: \(allowed.sorted().joined(separator: ", ")).")
        }
        let text: String
        switch name {
        case "container_list": text = try list(all: try flag(arguments, "all"))
        case "container_run": text = try run(Self.spec(arguments))
        case "container_exec": text = try exec(arguments)
        case "container_logs": text = try logs(arguments)
        default:
            let container = try string(arguments, "container")
            try engine.remove(container, force: true, volumes: true)
            text = "Removed \(container)."
        }
        // Each stream is already cut to its tail; the server's own cut would drop the newest lines.
        return [["type": "text", "text": text]]
    }

    private func list(all: Bool) throws -> String {
        let rows = try engine.list(all: all)
        guard !rows.isEmpty else { return all ? "No containers." : "No running containers." }
        return rows.map { $0.line + ($0.labels[ContainerEngine.agentLabel] != nil ? "  (yours)" : "") }.joined(separator: "\n")
    }

    static func spec(_ arguments: [String: Any]) throws -> RunSpec {
        var spec = RunSpec(image: try string(arguments, "image"))
        if arguments["name"] != nil { spec.name = try string(arguments, "name") }
        spec.ports = try strings(arguments, "ports").map(RunSpec.Port.parse)
        spec.env = try strings(arguments, "env").map(RunSpec.environment)
        spec.command = try strings(arguments, "command")
        spec.memoryMB = try number(arguments, "memory_mb", 1...1_000_000)
        spec.wait = try number(arguments, "wait_seconds", 0...maximumLimit) ?? RunSpec.defaultWait
        return spec
    }

    private func run(_ spec: RunSpec) throws -> String {
        let info = try engine.run(spec, progress: err)
        return (["\(info.name) is \(info.status)."] + info.ports.map(\.text)).joined(separator: "\n")
    }

    private func exec(_ arguments: [String: Any]) throws -> String {
        let command = try Self.strings(arguments, "command")
        guard !command.isEmpty else { throw ModelToolError("The request has no command.") }
        let seconds = try Self.number(arguments, "timeout_seconds", 1...Self.maximumLimit) ?? Self.execLimit
        var input = ExecInput.none
        if let stdin = arguments["stdin"] {
            guard let stdin = stdin as? String else { throw ModelToolError("stdin must be a string.") }
            input = .data(Data(stdin.utf8))
        }
        var out = TailBuffer(), errors = TailBuffer()
        let result = try engine.exec(try string(arguments, "container"), command: command,
                                     env: try Self.strings(arguments, "env").map(RunSpec.environment), input: input,
                                     limit: TimeInterval(seconds)) { stream, data in
            if stream == 2 { errors.append(data) } else { out.append(data) }
        }
        var report: [String] = []
        if !out.isEmpty { report.append("stdout:\n" + out.text) }
        if !errors.isEmpty { report.append("stderr:\n" + errors.text) }
        guard let code = result.exitCode else {
            throw ModelToolError((["The command did not finish within \(seconds) s. It may still be running in the container."] + report)
                .joined(separator: "\n"))
        }
        return (["exit code \(code)"] + report).joined(separator: "\n")
    }

    private func logs(_ arguments: [String: Any]) throws -> String {
        var buffer = TailBuffer()
        try engine.logs(try string(arguments, "container"), tail: try Self.number(arguments, "tail", 0...100_000) ?? 100) { _, data in
            buffer.append(data)
        }
        return buffer.isEmpty ? "No log output." : buffer.text
    }

    // MARK: - Arguments

    private func string(_ arguments: [String: Any], _ key: String) throws -> String { try Self.string(arguments, key) }

    private static func string(_ arguments: [String: Any], _ key: String) throws -> String {
        guard let value = arguments[key] as? String, !value.isEmpty else { throw ModelToolError("The request has no \(key).") }
        return value
    }

    private static func strings(_ arguments: [String: Any], _ key: String) throws -> [String] {
        guard let value = arguments[key] else { return [] }
        guard let list = value as? [String] else { throw ModelToolError("\(key) must be a list of strings.") }
        return list
    }

    private static func isBoolean(_ value: Any) -> Bool { CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() }

    private static func number(_ arguments: [String: Any], _ key: String, _ range: ClosedRange<Int>) throws -> Int? {
        guard let value = arguments[key] else { return nil }
        guard !isBoolean(value), let number = value as? Int, range.contains(number) else {
            throw ModelToolError("\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }

    private func flag(_ arguments: [String: Any], _ key: String) throws -> Bool {
        guard let value = arguments[key] else { return false }
        guard Self.isBoolean(value), let flag = value as? Bool else { throw ModelToolError("\(key) must be true or false.") }
        return flag
    }
}
