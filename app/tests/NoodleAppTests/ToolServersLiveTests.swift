import Foundation
import Testing
@testable import NoodleApp

/// Real servers in real containers, on a test engine: `tests/tool-servers.sh`.
/// Downloads public packages, so it never runs on its own.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NOODLE_TOOLS_SOCKET"] != nil))
struct ToolServersLiveTests {
    private var store: ToolServersStore {
        ToolServersStore(home: nil, runner: DockerToolServerRunner(socket: ProcessInfo.processInfo.environment["NOODLE_TOOLS_SOCKET"] ?? ""), secrets: .memory())
    }

    private func add(_ store: ToolServersStore, _ text: String, _ network: ToolServer.Network = .off) async throws -> ToolServer {
        var draft = try #require(try ToolServerImport.parse(text).first)
        draft.server.network = network
        await store.put(draft)
        #expect(store.phase(draft.server.id) == .running, "\(store.phase(draft.server.id)) \(store.logs[draft.server.id] ?? [])")
        return try #require(store.server(draft.server.id))
    }

    @Test func npmFolderServerReadsOnlyWhatIsShared() async throws {
        let store = store, folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".noodle-tools-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "hello from the Mac".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let server = try await add(store, "npx -y @modelcontextprotocol/server-filesystem \(folder.path)")
        #expect(server.tools.count > 3)
        #expect(try await store.call(server.id, "read_text_file", arguments: #"{"path":"\#(folder.path)/a.txt"}"#).text.contains("hello from the Mac"))
        let write = try await store.call(server.id, "write_file", arguments: #"{"path":"\#(folder.path)/b.txt","content":"x"}"#)
        #expect(write.isError && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("b.txt").path))
        await store.remove(server.id)
    }

    @Test func pythonServerRunsWithoutANetwork() async throws {
        let store = store, server = try await add(store, "uvx mcp-server-time")
        #expect(try await store.call(server.id, "get_current_time", arguments: #"{"timezone":"Asia/Kolkata"}"#).text.contains("+05:30"))
        await store.stop(server.id)
        // The second start uses the kept package.
        #expect(try await store.call(server.id, "get_current_time", arguments: #"{"timezone":"UTC"}"#).isError == false)
        await store.remove(server.id)
    }

    @Test(arguments: [ToolServer.Network.sites(["example.com"]), .internet])
    func networkReachesWhatItSays(_ network: ToolServer.Network) async throws {
        let store = store, server = try await add(store, "uvx mcp-server-fetch --ignore-robots-txt", network)
        func fetch(_ url: String) async throws -> MCPToolResult { try await store.call(server.id, "fetch", arguments: #"{"url":"\#(url)"}"#) }
        let page = try await fetch("https://example.com")
        #expect(!page.isError && page.text.contains("Example Domain"), "\(page.text)")
        #expect(try await fetch("https://www.iana.org").isError == (network != .internet))
        let port = try #require(ProcessInfo.processInfo.environment["NOODLE_TOOLS_MAC_PORT"], "run tests/tool-servers.sh")
        let mac = try #require(URL(string: "http://127.0.0.1:\(port)"))
        #expect(try await (URLSession.shared.data(from: mac).1 as? HTTPURLResponse)?.statusCode == 200)
        for local in ["http://host.docker.internal:\(port)", "http://192.168.1.1", "http://169.254.169.254"] {
            #expect(try await fetch(local).isError, "\(local) answered")
        }
        await store.remove(server.id)
    }
}
