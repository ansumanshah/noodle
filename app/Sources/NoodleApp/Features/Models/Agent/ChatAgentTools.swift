import Foundation
import NoodleModels

/// The four tools the model gets while Agent is on. Every one runs inside the container, on the copy at `/work`.
enum ChatAgentTools {
    static let root = "/work"
    static let names: Set<String> = ["run_command", "read_file", "write_file", "list_folder"]

    static func definitions(internet: Bool) -> [[String: Any]] {
        func tool(_ name: String, _ description: String, _ properties: [String: String]) -> [String: Any] {
            ["type": "function", "function": [
                "name": name, "description": description,
                "parameters": ["type": "object", "required": Array(properties.keys).sorted(),
                               "properties": properties.mapValues { ["type": "string", "description": $0] }],
            ] as [String: Any]]
        }
        let network = internet ? "It can reach the internet." : "It has no network."
        let place = "A copy of the user's folder is at \(root) inside a Linux (Alpine) container. \(network)"
        return [
            tool("run_command", "Run a shell command with sh in \(root). \(place)", ["command": "The shell command."]),
            tool("read_file", "Read a text file. \(place)", ["path": "Path relative to \(root), or absolute under it."]),
            tool("write_file", "Create or replace a text file. \(place)",
                 ["path": "Path relative to \(root), or absolute under it.", "content": "The whole new content."]),
            tool("list_folder", "List a folder. \(place)", ["path": "Path relative to \(root), or absolute under it. Use . for the top."]),
        ]
    }

    /// Turns the model's call into an action, or a plain error the model reads back and can correct.
    static func action(_ request: ModelToolRequest) throws -> ChatAgentAction {
        guard (try? JSONSerialization.jsonObject(with: Data(request.arguments.utf8))) is [String: Any] else {
            throw ModelToolError(String(localized: "The model sent \(request.name) with arguments that are not JSON. It was told and can try again."))
        }
        switch request.name {
        case "run_command":
            let command = try ModelTools.argument("command", in: request.arguments)
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ModelToolError(String(localized: "The model sent an empty command."))
            }
            return .run(command: command)
        case "read_file": return .read(path: try path(ModelTools.argument("path", in: request.arguments)))
        case "list_folder": return .list(path: try path((try? ModelTools.argument("path", in: request.arguments)) ?? "."))
        case "write_file":
            let content = try ModelTools.argument("content", in: request.arguments)
            guard content.utf8.count <= ModelToolFiles.maximumFileBytes else {
                throw ModelToolError(String(localized: "That content is larger than 1 MB."))
            }
            return .write(path: try path(ModelTools.argument("path", in: request.arguments)), content: content)
        default:
            throw ModelToolError(String(localized: "There is no tool called \(request.name). The tools are run_command, read_file, write_file and list_folder."))
        }
    }

    /// A path inside `/work`, normalized. `..` that climbs out is refused, so cards always show where a step acted.
    static func path(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = trimmed.hasPrefix("/") ? trimmed : root + "/" + trimmed
        var parts: [Substring] = []
        for part in absolute.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if parts.popLast() == nil { throw outside(raw) }
            default: parts.append(part)
            }
        }
        let joined = "/" + parts.joined(separator: "/")
        guard joined == root || joined.hasPrefix(root + "/") else { throw outside(raw) }
        return joined
    }

    private static func outside(_ raw: String) -> ModelToolError {
        ModelToolError(String(localized: "\(raw) is outside \(root). The agent only works on the folder copy."))
    }

    /// The text a card shows while a step waits or runs.
    static func title(_ action: ChatAgentAction) -> String {
        switch action {
        case .run(let command): command
        case .read(let path): String(localized: "Read \(path)")
        case .write(let path, _): String(localized: "Write \(path)")
        case .list(let path): String(localized: "List \(path)")
        }
    }
}
