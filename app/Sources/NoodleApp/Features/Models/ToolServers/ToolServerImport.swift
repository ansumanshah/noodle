import Foundation

/// A server read from what the person pasted, with its environment values and what still needs their attention.
struct ToolServerDraft: Equatable, Sendable {
    var server: ToolServer
    var values: [String: String] = [:]
    /// Things to settle before it can run, such as a folder that is not on this Mac.
    var notes: [String] = []
}

/// Reads the ways MCP servers are published: the `mcpServers` JSON every README shows, a command line, `claude mcp add …`,
/// or an image name. Everything becomes a container; a program that only exists on the Mac is refused with the reason.
enum ToolServerImport {
    static func parse(_ text: String) throws -> [ToolServerDraft] {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A README's code fence and shell prompt.
        if text.hasPrefix("```") { text = text.split(separator: "\n").dropFirst().filter { !$0.hasPrefix("```") }.joined(separator: "\n") }
        if text.hasPrefix("$ ") { text = String(text.dropFirst(2)) }
        guard !text.isEmpty else { throw ToolServerProblem(String(localized: "Paste a server’s setup first.")) }
        let drafts = text.hasPrefix("{") || text.hasPrefix("\"") ? try json(text) : [try commandLine(text)]
        return drafts.map { draft in
            guard ToolServerCommand.showsSecret(draft.server.command) else { return draft }
            var draft = draft
            draft.notes.append(String(localized: "This command has a password or key in it. It is kept as plain text with the setup. If the server can read it from an environment value, use that: Noodle keeps those in your Keychain."))
            return draft
        }
    }

    private static func json(_ text: String) throws -> [ToolServerDraft] {
        func object(_ text: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.json5Allowed])) as? [String: Any] }
        // A README often shows only `"github": { … }`, the part that goes inside.
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: ",").union(.whitespacesAndNewlines))
        guard let root = object(trimmed) ?? object("{" + trimmed + "}") else {
            throw ToolServerProblem(String(localized: "That is not valid JSON. Copy the whole block, from the first { to the last }."))
        }
        let holder = (root["mcp"] as? [String: Any]) ?? root
        if let servers = (holder["mcpServers"] ?? holder["servers"]) as? [String: Any] { return try entries(servers) }
        if root["command"] != nil || root["url"] != nil { return [try entry(root, name: nil)] }
        return try entries(root)
    }

    private static func entries(_ servers: [String: Any]) throws -> [ToolServerDraft] {
        let found = servers.compactMapValues { $0 as? [String: Any] }.filter { $0.value["command"] != nil || $0.value["url"] != nil || $0.value["serverUrl"] != nil }
        guard !found.isEmpty else { throw ToolServerProblem(String(localized: "There is no server in that JSON. It needs a \"command\".")) }
        return try found.sorted { $0.key < $1.key }.map { try entry($0.value, name: $0.key) }
    }

    private static func entry(_ object: [String: Any], name: String?) throws -> ToolServerDraft {
        guard let command = object["command"] as? String else {
            throw ToolServerProblem(String(localized: "\(name ?? String(localized: "This server")) runs on a website, not in a container. Noodle only runs servers that start with a command."))
        }
        // Some configs put the whole line in `command`.
        let words = try (object["args"] as? [Any]).map { [command] + $0.map { "\($0)" } } ?? ToolServerCommand.split(command)
        let environment = (object["env"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        return try draft(words, environment: environment, name: name)
    }

    private static func commandLine(_ text: String) throws -> ToolServerDraft {
        var words = try ToolServerCommand.split(text.replacingOccurrences(of: "\\\n", with: " "))
        var environment: [String: String] = [:], name: String?
        // `claude mcp add github -e TOKEN=x -- npx …`, and the same from Codex.
        if words.count > 3, words[1] == "mcp", words[2] == "add", ["claude", "codex", "gemini"].contains(words[0]) {
            words.removeFirst(3)
            while let word = words.first {
                words.removeFirst()
                if word == "--" { break }
                switch word {
                case "-e", "--env": if let pair = words.first { words.removeFirst(); environment.merge(pairs(pair)) { $1 } }
                case "-s", "--scope", "-t", "--transport": if !words.isEmpty { words.removeFirst() }
                default:
                    guard !word.hasPrefix("-") else { throw ToolServerProblem(String(localized: "Noodle does not know the option \(word).")) }
                    if name == nil { name = word } else { words.insert(word, at: 0); return try draft(words, environment: environment, name: name) }
                }
            }
        }
        if words.first == "env" { words.removeFirst() }
        while let word = words.first, word.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil {
            environment.merge(pairs(word)) { $1 }
            words.removeFirst()
        }
        guard let first = words.first else { throw ToolServerProblem(String(localized: "There is no command in that text.")) }
        if words.count == 1 {
            if first.hasPrefix("@") { words = ["npx", "-y", first] } else if first.contains("/") { return try image(first, [], environment, name) }
        }
        return try draft(words, environment: environment, name: name)
    }

    static func pairs(_ word: String) -> [String: String] {
        let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return [parts[0]: parts.count > 1 ? parts[1] : ""]
    }

    private static func draft(_ words: [String], environment: [String: String], name: String?) throws -> ToolServerDraft {
        guard let program = words.first.map({ ($0 as NSString).lastPathComponent }) else { throw ToolServerProblem(String(localized: "There is no command in that text.")) }
        let arguments = Array(words.dropFirst())
        switch program {
        case "npx", "bunx": return try package(.npm, arguments, environment, name)
        case "pnpm" where arguments.first == "dlx", "bun" where arguments.first == "x", "npm" where arguments.first == "exec":
            return try package(.npm, Array(arguments.dropFirst()), environment, name)
        case "uvx": return try package(.python, arguments, environment, name)
        case "uv" where arguments.starts(with: ["tool", "run"]): return try package(.python, Array(arguments.dropFirst(2)), environment, name)
        case "docker" where arguments.first == "run", "podman" where arguments.first == "run":
            return try docker(Array(arguments.dropFirst()), environment, name)
        case "docker" where arguments.starts(with: ["container", "run"]): return try docker(Array(arguments.dropFirst(2)), environment, name)
        default:
            throw ToolServerProblem(String(localized: "“\(program)” is a program on a Mac, and Noodle only runs tools in containers. Look for the npx, uvx or docker run setup in the server’s README."))
        }
    }

    private static func package(_ source: ToolServer.Source, _ arguments: [String], _ environment: [String: String], _ name: String?) throws -> ToolServerDraft {
        let words = ToolServerCommand.withoutPrompts(source, arguments)
        guard let package = ToolServerCommand.package(source, words) else {
            throw ToolServerProblem(String(localized: "The command does not name a package to run."))
        }
        var server = ToolServer(name: name ?? shortName(package), source: source, image: source == .npm ? ToolServer.nodeImage : ToolServer.pythonImage,
                                command: words, variables: environment.keys.sorted())
        var notes: [String] = []
        // A path to a folder on this Mac is a folder the server wants: share it under the same path, so the command still fits.
        for word in words where word.hasPrefix("/") || word.hasPrefix("~") {
            addFolder(word, target: nil, to: &server, &notes)
        }
        server.command = words.map { $0.hasPrefix("~") ? ($0 as NSString).expandingTildeInPath : $0 }
        return ToolServerDraft(server: server, values: environment, notes: notes)
    }

    static func addFolder(_ path: String, target: String?, to server: inout ToolServer, _ notes: inout [String]) {
        let full = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), isDirectory.boolValue else {
            notes.append(String(localized: "\(path) is not a folder on this Mac. Add the folder you want to share."))
            return
        }
        server.mounts.append(.init(source: full, target: target ?? full))
    }

    static func image(_ image: String, _ command: [String], _ environment: [String: String], _ name: String?) throws -> ToolServerDraft {
        guard image.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/@-]*$"#, options: .regularExpression) != nil else {
            throw ToolServerProblem(String(localized: "“\(image)” is not an image name."))
        }
        return ToolServerDraft(server: ToolServer(name: name ?? shortName(image), image: image, command: command, variables: environment.keys.sorted()), values: environment)
    }

    /// `@modelcontextprotocol/server-github@1.2` → `github`; `ghcr.io/github/github-mcp-server:v1` → `github`.
    static func shortName(_ package: String) -> String {
        var name = package.split(separator: "/").last.map(String.init) ?? package
        name = String(name.prefix { !"@:=[<>~".contains($0) })
        for part in ["mcp-server-", "server-", "mcp-", "-mcp-server", "-mcp", "-server", "_mcp"] {
            if name.hasPrefix(part) { name.removeFirst(part.count) }
            if name.hasSuffix(part), name.count > part.count { name.removeLast(part.count) }
        }
        return name.isEmpty || name == "mcp" ? package.split(separator: "/").dropLast().last.map(String.init) ?? package : name
    }
}
