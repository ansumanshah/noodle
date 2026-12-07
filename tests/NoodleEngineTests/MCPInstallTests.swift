import Foundation
import Testing
@testable import NoodleCLI

@Suite struct MCPInstallTests {
    private let home: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-home-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func apply(_ client: MCPClient, remove: Bool = false) throws -> String {
        try client.apply(command: "/Applications/Noodle.app/Contents/MacOS/noodle", remove: remove, home: home, environment: [:])
    }

    @Test func cursorKeepsOtherServersAndRemovesOnlyNoodle() throws {
        let file = home.appendingPathComponent(".cursor/mcp.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"theme":"dark","mcpServers":{"other":{"command":"other-server"}}}"#.utf8)
        try original.write(to: file)

        _ = try apply(.cursor)
        let installed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let servers = try #require(installed["mcpServers"] as? [String: Any])
        #expect((servers["noodle"] as? [String: Any])?["args"] as? [String] == ["mcp"])
        #expect(servers["other"] != nil && installed["theme"] as? String == "dark")
        #expect(try Data(contentsOf: file.appendingPathExtension("noodle-backup")) == original)
        #expect(try apply(.cursor).hasPrefix("Noodle is already"))

        _ = try apply(.cursor, remove: true)
        let removed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((removed["mcpServers"] as? [String: Any])?.keys.sorted() == ["other"] && removed["theme"] as? String == "dark")
    }

    @Test func cursorRefusesAFileThatIsNotJSON() throws {
        let file = home.appendingPathComponent(".cursor/mcp.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(throws: MCPClient.Refused.self) { try apply(.cursor) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
    }

    @Test func codexAppendsAMarkedTableAndRemovesOnlyIt() throws {
        let file = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"other\"\n"
        try Data(original.utf8).write(to: file)

        _ = try apply(.codex)
        let installed = try String(contentsOf: file, encoding: .utf8)
        #expect(installed.hasPrefix(original) && installed.contains("[mcp_servers.noodle]\ncommand = \"/Applications/Noodle.app/Contents/MacOS/noodle\"\nargs = [\"mcp\"]"))
        #expect(try apply(.codex).hasPrefix("Noodle is already"))
        #expect(try String(contentsOf: file, encoding: .utf8) == installed)

        _ = try apply(.codex, remove: true)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
        #expect(try apply(.codex, remove: true).hasPrefix("Noodle was not"))
    }

    @Test func codexRefusesATableTheUserWrote() throws {
        let file = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[mcp_servers.noodle]\ncommand = \"mine\"\n".utf8).write(to: file)
        #expect(throws: MCPClient.Refused.self) { try apply(.codex) }
    }

    @Test func claudeCodeGetsTheCommandAndNoFileIsWritten() throws {
        #expect(try apply(.claudeCode) == "Run: claude mcp add --scope user noodle -- /Applications/Noodle.app/Contents/MacOS/noodle mcp")
        #expect(try apply(.claudeCode, remove: true) == "Run: claude mcp remove --scope user noodle")
        #expect(MCPClient.claudeCode.file(home: home, environment: [:]) == nil)
    }
}
