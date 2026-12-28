import Foundation
import NoodleCore
import Testing
@testable import NoodleCLI

@Suite struct DatabaseCommandTests {
    /// A stand-in for `noodle-database` that keeps what it was sent and answers with `reply`.
    private func helper(_ reply: DatabaseReply, log: URL) throws -> String {
        let folder = testFolder.appendingPathComponent("db-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let answer = folder.appendingPathComponent("answer"), script = folder.appendingPathComponent("noodle-database")
        try JSONEncoder().encode(reply).write(to: answer)
        try Data("#!/bin/sh\nprintf '%s ' \"$#\" > '\(log.path)'\ncat >> '\(log.path)'\ncat '\(answer.path)'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }

    private func engine() throws -> FakeDockerEngine {
        try FakeDockerEngine { request in
            if request.path.hasPrefix("/containers/json") {
                return .json(200, [["Id": "a1", "Names": ["/shop"], "Image": "postgres:17", "State": "running", "Status": "Up",
                                    "Ports": [["PrivatePort": 5432, "PublicPort": 5544, "Type": "tcp", "IP": "127.0.0.1"]]] as [String: Any]])
            }
            return .json(200, ["Id": "a1", "Name": "/shop", "Config": ["Env": ["POSTGRES_PASSWORD=hunter2"], "Cmd": ["postgres"]]] as [String: Any])
        }
    }

    private func call(_ client: DatabaseClient?, _ name: String, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let server = MCPServer(version: "test", folders: { [] }, databases: client.map(MCPDatabaseTools.init))
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
        let data = try #require(await server.reply(to: try JSONSerialization.data(withJSONObject: request)))
        let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        if let error = reply["error"] as? [String: Any] { return (error["message"] as? String ?? "", true) }
        let result = try #require(reply["result"] as? [String: Any])
        return ((result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    @Test func theToolsAreOffUnlessTurnedOnAndOnlyRead() async throws {
        #expect(try await call(nil, "database_list", [:]).text == "Unknown tool: database_list")
        for tool in MCPDatabaseTools.tools { #expect((tool["annotations"] as? [String: Bool])?["readOnlyHint"] == true) }
        #expect(MCPDatabaseTools.tools.compactMap { $0["name"] as? String } == ["database_list", "database_tables", "database_query"])
    }

    @Test func aQueryReachesTheHelperOnStandardInputAndItsRowsComeBack() async throws {
        let fake = try engine(), log = testFolder.appendingPathComponent("dblog-\(UUID().uuidString.prefix(8))")
        var reply = DatabaseReply()
        (reply.columns, reply.rows, reply.hasMore) = (["name", "n"], [[.string("a\u{1B}[2Jb"), .int(1)], [.null, .int(22)]], true)
        let client = DatabaseClient(engine: ContainerEngine(socketPath: fake.path), helper: try helper(reply, log: log))
        let answer = try await call(client, "database_query", ["name": "shop", "sql": "select 1", "limit": 2])
        #expect(answer.text == "name    n\na [2Jb  1\nnull    22\nOnly the first 2 rows are shown." && !answer.isError)
        let sent = try String(contentsOf: log, encoding: .utf8)
        #expect(sent.hasPrefix("0 "), "nothing, passwords least of all, goes into arguments")
        let request = try JSONDecoder().decode(DatabaseRequest.self, from: Data(sent.dropFirst(2).utf8))
        #expect(request.name == "shop" && request.sql == "select 1" && request.limit == 2 && request.containers.first?.environment == ["POSTGRES_PASSWORD=hunter2"])
        #expect(request.containers.first?.ports.first?.outside == 5544)
        #expect(request.containers.first?.id == "a1")
        #expect(request.socketPath == fake.path)
    }

    @Test func wrongArgumentsAndRefusalsAreErrors() async throws {
        let fake = try engine(), log = testFolder.appendingPathComponent("dblog-\(UUID().uuidString.prefix(8))")
        var reply = DatabaseReply()
        reply.error = "No running container is named x."
        let client = DatabaseClient(engine: ContainerEngine(socketPath: fake.path), helper: try helper(reply, log: log))
        #expect(try await call(client, "database_query", ["name": "x"]).text == "The request has no sql.")
        #expect(try await call(client, "database_query", ["name": "x", "sql": "s", "limit": true]).isError)
        #expect(try await call(client, "database_tables", ["name": "x", "address": "postgres://prod"]).text == "database_tables has no argument address.")
        let refused = try await call(client, "database_tables", ["name": "x"])
        #expect(refused.isError && refused.text.contains("No running container is named x."))
        let missing = DatabaseClient(engine: ContainerEngine(socketPath: fake.path), helper: "/nowhere/noodle-database")
        #expect(try await call(missing, "database_list", [:]).text.contains("Update Noodle"))
    }

    @Test func databaseToolsAreInstalledBesideContainerTools() throws {
        let home = testFolder.appendingPathComponent("home-\(UUID().uuidString.prefix(8))")
        let command = try MCPClient.claudeCode.apply(command: "/n/noodle", remove: false, extra: ["--containers", "--databases"], home: home, environment: [:])
        #expect(command == "Run: claude mcp add --scope user noodle -- /n/noodle mcp --containers --databases")
        let written = try MCPClient.codex("", command: "/n/noodle", arguments: ["mcp", "--databases"])
        #expect(try MCPClient.codex(written, command: nil) == "")
    }
}
