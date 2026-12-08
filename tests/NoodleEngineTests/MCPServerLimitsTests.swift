import Foundation
import Testing
@testable import NoodleCLI

/// Per-tool timeouts and image results of `noodle mcp` (ADR 0028).
@Suite struct MCPServerLimitsTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-limits-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }()

    private func call(_ server: MCPServer, _ name: String, _ arguments: [String: String]) async throws -> (content: [[String: Any]], isError: Bool) {
        let request = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]] as [String: Any]
        let reply = try #require(await server.reply(to: JSONSerialization.data(withJSONObject: request)))
        let result = try #require((try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["result"] as? [String: Any])
        return (result["content"] as? [[String: Any]] ?? [], result["isError"] as? Bool ?? false)
    }

    @Test func aSlowToolAnswersWithAnErrorInsteadOfHanging() async throws {
        var server = MCPServer(version: "test", folders: { [] }, readPage: { _ in try await Task.sleep(for: .seconds(30)); return "late" })
        server.timeout = { _ in .milliseconds(100) }
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await call(server, "read_web_page", ["url": "https://example.com"])
        #expect(result.isError && (result.content.first?["text"] as? String)?.contains("read_web_page took longer") == true)
        // Far below the fake tool's 30 s; loose because a busy parallel test run can start the 100 ms timer late.
        #expect(start.duration(to: clock.now) < .seconds(20))
    }

    @Test func timeoutsFitTheTool() {
        #expect(MCPServer.timeout("read_web_page") == .seconds(20))
        #expect(MCPServer.timeout("search_folder") == .seconds(10))
        #expect(MCPServer.timeout("read_file") == .seconds(5))
    }

    @Test func imageFilesComeBackAsImageContentUpToFiveMegabytes() async throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3])
        try bytes.write(to: folder.appendingPathComponent("a.PNG"))
        let big = folder.appendingPathComponent("big.jpg")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(MCPServer.maximumImageBytes + 1))
        try handle.close()
        let server = MCPServer(version: "test", folders: { [folder.path] })

        let image = try await call(server, "read_file", ["path": folder.appendingPathComponent("a.PNG").path])
        #expect(!image.isError && image.content.count == 1)
        #expect(image.content[0]["type"] as? String == "image" && image.content[0]["mimeType"] as? String == "image/png")
        #expect(image.content[0]["data"] as? String == bytes.base64EncodedString())
        let tooBig = try await call(server, "read_file", ["path": big.path])
        #expect(tooBig.isError)
    }
}
