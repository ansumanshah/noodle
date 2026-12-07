import Foundation
import Testing
@testable import NoodleCLI

@Suite struct MCPServerTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try? Data("one\nHello there\n".utf8).write(to: url.appendingPathComponent("sub/a.txt"))
        return url.resolvingSymlinksInPath()
    }()

    private func server(folders: [String]? = nil) -> MCPServer {
        let shared = folders ?? [folder.path]
        return MCPServer(version: "test", folders: { shared }, readPage: { "page \($0.absoluteString)" })
    }

    private func send(_ server: MCPServer, _ json: String) async throws -> [String: Any] {
        let reply = try #require(await server.reply(to: Data(json.utf8)))
        return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: [String: String]) async throws -> (text: String, isError: Bool) {
        let request = ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": name, "arguments": arguments]] as [String: Any]
        let reply = try await send(server, String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self))
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (content.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    @Test func initializeNegotiatesTheVersionAndListsTools() async throws {
        let s = server()
        let known = try await send(s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        let result = try #require(known["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18" && known["id"] as? Int == 1)
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
        let unknown = try await send(s, #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect((unknown["result"] as? [String: Any])?["protocolVersion"] as? String == MCPServer.protocolVersions[0])
        #expect(await s.reply(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)

        let list = try await send(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        #expect(names == ["read_web_page", "list_folder", "read_file", "search_folder"])
    }

    @Test func fileToolsWorkInsideApprovedFolders() async throws {
        let s = server()
        #expect(try await call(s, "read_file", ["path": folder.appendingPathComponent("sub/a.txt").path]) == ("one\nHello there\n", false))
        #expect(try await call(s, "list_folder", [:]) == ("sub/", false))
        let found = try await call(s, "search_folder", ["path": folder.path, "query": "hello"])
        #expect(found.text.hasSuffix("sub/a.txt:2: Hello there") && !found.isError)
        #expect(try await call(s, "read_web_page", ["url": "https://example.com"]) == ("page https://example.com", false))
    }

    @Test func pathsOutsideApprovedFoldersAreRefused() async throws {
        let s = server()
        let outside = try await call(s, "read_file", ["path": "/etc/hosts"])
        #expect(outside.isError && outside.text.contains("outside the folders shared"))
        let escape = try await call(s, "read_file", ["path": folder.path + "/../" + folder.lastPathComponent + "x"])
        #expect(escape.isError)
        let none = try await call(server(folders: []), "list_folder", [:])
        #expect(none.isError && none.text.contains("noodle mcp folders add"))
    }

    @Test func privateAddressesAreRefused() async throws {
        let s = MCPServer(version: "test", folders: { [] })
        for url in ["https://127.0.0.1/", "https://localhost/", "https://10.0.0.1/", "http://example.com/"] {
            let result = try await call(s, "read_web_page", ["url": url])
            #expect(result.isError, "\(url): \(result.text)")
        }
    }

    @Test func protocolErrors() async throws {
        let s = server()
        let unknownTool = try await send(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"write_file"}}"#)
        #expect((unknownTool["error"] as? [String: Any])?["code"] as? Int == -32602)
        let unknownMethod = try await send(s, #"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#)
        #expect((unknownMethod["error"] as? [String: Any])?["code"] as? Int == -32601)
        let parse = try await send(s, "{nope")
        #expect((parse["error"] as? [String: Any])?["code"] as? Int == -32700 && parse["id"] is NSNull)
    }

    @Test func longResultsAreCutOnACharacterBoundary() {
        let text = String(repeating: "é", count: MCPServer.maximumResultBytes)
        let cut = MCPServer.cut(text)
        #expect(cut.hasSuffix("[Cut to fit.]") && cut.utf8.count <= MCPServer.maximumResultBytes + 20 && !cut.contains("\u{FFFD}"))
    }
}
