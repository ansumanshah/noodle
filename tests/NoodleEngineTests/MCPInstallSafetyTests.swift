import Foundation
import Testing
@testable import NoodleCLI

@Suite struct MCPInstallSafetyTests {
    private let home: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-home-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }()
    private var config: URL { home.appendingPathComponent(".codex/config.toml") }

    private func apply(remove: Bool = false) throws -> String {
        try MCPClient.codex.apply(command: "/bin/noodle", remove: remove, home: home, environment: [:])
    }

    @Test func anEditedBlockIsRefusedAndLeftAlone() throws {
        _ = try apply()
        let edited = try String(contentsOf: config, encoding: .utf8)
            .replacingOccurrences(of: #"args = ["mcp"]"#, with: #"args = ["mcp", "--x"]"#)
        try Data(edited.utf8).write(to: config)
        #expect(throws: MCPClient.Refused.self) { try apply(remove: true) }
        #expect(throws: MCPClient.Refused.self) { try apply() }
        #expect(try String(contentsOf: config, encoding: .utf8) == edited)
    }

    @Test func everySpellingOfANoodleServerIsRefused() {
        for text in [#"[mcp_servers."noodle"]"#, "[ mcp_servers . 'noodle' ]", #"mcp_servers.noodle.command = "x""#,
                     "[mcp_servers]\nnoodle = { command = \"x\" }", "[mcp_servers]\nnoodle.command = \"x\"",
                     #"mcp_servers = { other = { command = "y" }, noodle = { command = "x" } }"#, "[mcp_servers.noodle.env]"] {
            #expect(MCPClient.definesNoodle(text.components(separatedBy: "\n")), "\(text)")
        }
        for text in ["[mcp_servers.noodlex]", "# [mcp_servers.noodle]", "[profiles.a]\nmcp_servers.other = 1"] {
            #expect(!MCPClient.definesNoodle(text.components(separatedBy: "\n")), "\(text)")
        }
    }

    @Test func aSymlinkedConfigStaysALink() throws {
        let real = home.appendingPathComponent("dotfiles/config.toml")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("model = \"o3\"\n".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: real)
        _ = try apply()
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: config.path)) == real.path)
        #expect(try String(contentsOf: real, encoding: .utf8).contains("[mcp_servers.noodle]"))
    }

    @Test func theFirstBackupIsKeptWithItsPermissions() throws {
        try Data("model = \"o3\"\n".utf8).write(to: config)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        _ = try apply()
        _ = try apply(remove: true)
        _ = try MCPClient.codex.apply(command: "/other/noodle", remove: false, home: home, environment: [:])
        let backup = config.appendingPathExtension("noodle-backup")
        #expect(try String(contentsOf: backup, encoding: .utf8) == "model = \"o3\"\n")
        #expect(try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func anUnreadableConfigIsNeverReplaced() throws {
        try Data("model = \"o3\"\n".utf8).write(to: config)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: config.path)
        #expect(throws: MCPClient.Refused.self) { try apply() }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        #expect(try String(contentsOf: config, encoding: .utf8) == "model = \"o3\"\n")
    }
}
