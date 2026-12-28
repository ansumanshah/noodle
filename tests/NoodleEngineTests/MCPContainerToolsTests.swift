import Foundation
import Testing
@testable import NoodleCLI

@Suite struct MCPContainerToolsTests {
    private typealias Fake = FakeDockerEngine

    private func server(_ socket: String?) -> MCPServer {
        MCPServer(version: "test", folders: { [] }, containers: socket.map { MCPContainerTools(socketPath: $0) })
    }

    private func send(_ server: MCPServer, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
        let reply = try #require(await server.reply(to: try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let reply = try await send(server, "tools/call", ["name": name, "arguments": arguments])
        let result = try #require(reply["result"] as? [String: Any])
        return ((result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    private func names(_ server: MCPServer) async throws -> [String] {
        let result = try #require(try await send(server, "tools/list")["result"] as? [String: Any])
        return (result["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { $0.hasPrefix("container_") }
    }

    @Test func containerToolsAreOffUnlessTurnedOn() async throws {
        #expect(try await names(server(nil)) == [])
        let refused = try await send(server(nil), "tools/call", ["name": "container_run", "arguments": ["image": "redis"]])
        #expect((refused["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(try await names(server("/nowhere")) == ["container_list", "container_run", "container_exec", "container_logs", "container_remove"])
    }

    @Test func unknownAndWrongArgumentsAreRefusedBeforeTheEngine() async throws {
        let fake = try Fake { _ in .json(500, [String: String]()) }
        let s = server(fake.path)
        for extra in ["volumes", "binds", "privileged", "network", "cap_add", "labels"] {
            let result = try await call(s, "container_run", ["image": "redis", extra: "x"])
            #expect(result.isError && result.text.contains("has no argument \(extra)"), "\(result.text)")
        }
        let wrong: [(String, [String: Any])] = [
            ("container_run", [:]), ("container_run", ["image": "a", "ports": [80]]), ("container_run", ["image": "a", "ports": ["0.0.0.0:80:80"]]),
            ("container_run", ["image": "a", "memory_mb": true]), ("container_run", ["image": "a", "wait_seconds": 601]),
            ("container_exec", ["container": "m"]), ("container_exec", ["container": "m", "command": ["id"], "timeout_seconds": 601]),
            ("container_exec", ["container": "m", "command": ["id"], "user": "root"]), ("container_list", ["all": 1]),
        ]
        for (name, arguments) in wrong {
            #expect(try await call(s, name, arguments).isError, "\(name) \(arguments)")
        }
        #expect(fake.requests.isEmpty)
    }

    @Test func listShowsNoEnvironmentAndMarksItsOwn() async throws {
        let fake = try Fake { _ in
            .json(200, [["Id": "1", "Names": ["/pg"], "Image": "postgres", "State": "running", "Labels": ["dev.getnoodle.mcp": "1"],
                         "Env": ["SECRET=hunter2"], "Ports": [["PrivatePort": 5432, "PublicPort": 50000, "IP": "127.0.0.1", "Type": "tcp"]]]])
        }
        let result = try await call(server(fake.path), "container_list", [:])
        #expect(result.text == "pg  postgres  running  5432/tcp at 127.0.0.1:50000  (yours)" && !result.isError)
    }

    @Test func execAndRemoveRefuseOtherContainersAsErrorResults() async throws {
        let fake = try Fake { _ in .json(200, Fake.container(name: "theirs", labelled: false)) }
        let s = server(fake.path)
        for (name, arguments) in [("container_exec", ["container": "theirs", "command": ["env"]] as [String: Any]),
                                  ("container_remove", ["container": "theirs"])] {
            let result = try await call(s, name, arguments)
            #expect(result.isError && result.text.contains("not made by these tools") && !result.text.contains("hunter2"), "\(result.text)")
        }
        #expect(fake.requests.allSatisfy { $0.method == "GET" })
    }

    @Test func longExecOutputKeepsItsEndAndSaysSo() async throws {
        let fake = try Fake { request in
            if request.path == "/exec/e1/start" {
                let long = String(repeating: "a", count: 100_000) + "END"
                return .upgrade(frames: Fake.frame(1, long) + Fake.frame(2, long), readsInput: false, piece: 50_000)
            }
            if request.path.hasPrefix("/exec/") { return .json(200, ["Running": false, "ExitCode": 1]) }
            if request.method == "POST" { return .json(201, ["Id": "e1"]) }
            return .json(200, Fake.container(name: "mine", labelled: true))
        }
        let result = try await call(server(fake.path), "container_exec", ["container": "mine", "command": ["yes"]])
        #expect(!result.isError && result.text.hasPrefix("exit code 1\nstdout:\n[Cut: only the last 64 KB of 100003 bytes"))
        #expect(result.text.contains("END\nstderr:\n[Cut: ") && result.text.hasSuffix("END"))
        #expect(result.text.utf8.count < 132_000)
    }

    @Test func installWritesTheContainersFlag() throws {
        let home = testFolder.appendingPathComponent("mcp-containers-\(UUID().uuidString)", isDirectory: true)
        let file = home.appendingPathComponent(".codex/config.toml")
        func apply(_ client: MCPClient, extra: [String] = [], remove: Bool = false) throws -> String {
            try client.apply(command: "/n/noodle", remove: remove, extra: extra, home: home, environment: [:])
        }
        _ = try apply(.codex, extra: ["--containers"])
        #expect(try String(contentsOf: file, encoding: .utf8).contains("args = [\"mcp\", \"--containers\"]"))
        _ = try apply(.codex)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("args = [\"mcp\"]\n"))
        _ = try apply(.codex, extra: ["--containers"])
        _ = try apply(.codex, remove: true)
        #expect(try String(contentsOf: file, encoding: .utf8).isEmpty)
        _ = try apply(.cursor, extra: ["--containers"])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: home.appendingPathComponent(".cursor/mcp.json"))) as? [String: Any]
        let servers = json?["mcpServers"] as? [String: [String: Any]]
        #expect(servers?["noodle"]?["args"] as? [String] == ["mcp", "--containers"])
        #expect(try apply(.claudeCode, extra: ["--containers"]) == "Run: claude mcp add --scope user noodle -- /n/noodle mcp --containers")
    }
}
