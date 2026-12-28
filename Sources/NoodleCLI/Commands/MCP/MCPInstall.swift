import Foundation
import NoodleModels

/// `noodle mcp install --client …`: adds or removes only the `noodle` server in an agent's MCP config. Other servers
/// and settings stay as they were, and the file as it was before each change is kept beside it as `<name>.noodle-backup`.
enum MCPClient: String, CaseIterable {
    case claudeCode = "claude-code", codex, cursor

    struct Refused: LocalizedError { let errorDescription: String? }

    /// nil for Claude Code: its user config (`~/.claude.json`) is rewritten by every running session, so Noodle
    /// prints the `claude mcp` command instead of editing it.
    func file(home: URL, environment: [String: String]) -> URL? {
        switch self {
        case .claudeCode: return nil
        case .codex:
            let folder = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
                ?? home.appendingPathComponent(".codex", isDirectory: true)
            return folder.appendingPathComponent("config.toml")
        case .cursor: return home.appendingPathComponent(".cursor/mcp.json")
        }
    }

    /// Changes the config and returns what to tell the user. `command` is the absolute path of `noodle`.
    /// Tools that are off unless asked for, in the order they are written.
    static let extras = ["--containers", "--databases"]

    func apply(command: String, remove: Bool, extra: [String] = [], home: URL, environment: [String: String]) throws -> String {
        let arguments = ["mcp"] + extra
        guard let configured = file(home: home, environment: environment) else {
            return remove ? "Run: claude mcp remove --scope user noodle"
                : "Run: claude mcp add --scope user noodle -- \(Self.shellQuoted(command)) \(arguments.joined(separator: " "))"
        }
        // A dotfile manager's symlink (stow, chezmoi) stays a link: the file it points to is the one changed.
        let file = configured.resolvingSymlinksInPath()
        var info = stat()
        var old: Data?
        if lstat(file.path, &info) == 0 {
            do { old = try Data(contentsOf: file) } catch {
                throw Refused(errorDescription: "\(file.path) could not be read, so it was left unchanged: \(error.localizedDescription)")
            }
        }
        let new = try self == .cursor ? Self.cursor(old, command: remove ? nil : command, arguments: arguments)
            : Data(Self.codex(String(decoding: old ?? Data(), as: UTF8.self), command: remove ? nil : command, arguments: arguments).utf8)
        guard new != (old ?? Data()) else { return remove ? "Noodle was not in \(file.path)." : "Noodle is already in \(file.path)." }
        // The first backup is the user's own file; later ones would only hold Noodle's edits, so it is never replaced.
        let backup = file.appendingPathExtension("noodle-backup")
        if old != nil, !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.copyItem(at: file, to: backup) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ModelToolFiles.replace(file.path, with: new)
        let saved = FileManager.default.fileExists(atPath: backup.path) ? " Your file from before Noodle first changed it is at \(backup.path)." : ""
        return (remove ? "Removed Noodle from \(file.path)." : "Added Noodle to \(file.path). Restart the agent to load it.") + saved
    }

    // MARK: - Cursor (JSON)

    static func cursor(_ data: Data?, command: String?, arguments: [String] = ["mcp"]) throws -> Data {
        var object: [String: Any] = [:]
        if let data, !data.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Refused(errorDescription: "~/.cursor/mcp.json is not a JSON object, so it was left unchanged.")
            }
            object = parsed
        }
        guard var servers = (object["mcpServers"] ?? [String: Any]()) as? [String: Any] else {
            throw Refused(errorDescription: "mcpServers in ~/.cursor/mcp.json is not an object, so it was left unchanged.")
        }
        if let command { servers["noodle"] = ["command": command, "args": arguments] } else {
            guard servers.removeValue(forKey: "noodle") != nil else { return data ?? Data() }
        }
        object["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }

    // MARK: - Codex (TOML)

    static let begin = "# BEGIN noodle mcp: written by `noodle mcp install --client codex`"
    static let end = "# END noodle mcp"

    /// The text with Noodle's marked block removed, then appended again when `command` is set. A block that is not
    /// exactly what Noodle writes, or a `noodle` server the user defined in any TOML spelling, is refused.
    static func codex(_ text: String, command: String?, arguments: [String] = ["mcp"]) throws -> String {
        var lines = text.components(separatedBy: "\n"), hadBlock = false
        if let start = lines.firstIndex(of: begin) {
            guard start + 4 < lines.count, lines[start + 1] == "[mcp_servers.noodle]", isCommandLine(lines[start + 2]),
                  [["mcp"], ["mcp"] + extras, ["mcp", extras[0]], ["mcp", extras[1]]].map(argumentsLine).contains(lines[start + 3]), lines[start + 4] == end, !lines[(start + 5)...].contains(begin) else {
                throw Refused(errorDescription: "The Noodle block in config.toml was edited, so the file was left unchanged. Remove the block by hand, then try again.")
            }
            lines.removeSubrange(start...(start + 4))
            hadBlock = true
        }
        guard hadBlock || command != nil else { return text }
        var kept = lines.joined(separator: "\n")
        if hadBlock { while kept.hasSuffix("\n\n") { kept.removeLast() } }
        guard let command else { return kept }
        if definesNoodle(lines) {
            throw Refused(errorDescription: "config.toml already defines an mcp_servers.noodle server that Noodle did not write, so it was left unchanged.")
        }
        if !kept.isEmpty && !kept.hasSuffix("\n") { kept += "\n" }
        return kept + (kept.isEmpty ? "" : "\n") + """
        \(begin)
        [mcp_servers.noodle]
        command = \(toml(command))
        \(argumentsLine(arguments))
        \(end)

        """
    }

    static func argumentsLine(_ arguments: [String]) -> String {
        "args = [" + arguments.map(toml).joined(separator: ", ") + "]"
    }

    /// `command = "<basic string>"` and nothing else, as `toml(_:)` writes it.
    static func isCommandLine(_ line: String) -> Bool {
        line.wholeMatch(of: /command = "(?:[^"\\]|\\.)*"/) != nil
    }

    // shortcut: line based, so text inside a multi-line string can match too; that only refuses, never overwrites.
    /// True when any line defines `mcp_servers.noodle`: a table header (`[mcp_servers.noodle]`, quoted, nested or
    /// `[[…]]`), a dotted key (`mcp_servers.noodle.command = …`, or `noodle = …` under `[mcp_servers]`) or an inline table.
    static func definesNoodle(_ lines: [String]) -> Bool {
        func isNoodle(_ name: String) -> Bool { name == "mcp_servers.noodle" || name.hasPrefix("mcp_servers.noodle.") }
        var table = ""
        for line in lines {
            let compact = String(line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                .filter { !" \t\"'".contains($0) }
            if compact.hasPrefix("[") {
                table = compact.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if isNoodle(table) { return true }
                continue
            }
            guard let equals = compact.firstIndex(of: "=") else { continue }
            let key = (table.isEmpty ? "" : table + ".") + compact[..<equals]
            if isNoodle(key) { return true }
            if key == "mcp_servers", compact.contains("{noodle=") || compact.contains(",noodle=") { return true }
        }
        return false
    }

    /// A TOML basic string.
    static func toml(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func shellQuoted(_ value: String) -> String {
        value.allSatisfy { $0.isLetter || $0.isNumber || "/._-".contains($0) } ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
