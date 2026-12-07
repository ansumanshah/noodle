import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// The chat tools loop against a real running tool-capable model. Opt-in:
/// `noodle model serve <id>; noodle model endpoint --json > /tmp/ep.json; NOODLE_LIVE_ENDPOINT=/tmp/ep.json swift test --filter ModelToolsLiveTests`
@MainActor struct ModelToolsLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_LIVE_ENDPOINT"] != nil), .timeLimit(.minutes(5)))
    func readsAFileThroughTheToolLoop() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["NOODLE_LIVE_ENDPOINT"])
        let endpoint = try JSONDecoder().decode(LocalModelEndpoint.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-live-tools.\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "The launch code word is PAPAYA.".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let root = folder.resolvingSymlinksInPath().path

        let session = ModelToolSession()
        let context = ModelToolSession.Context(folders: [root])
        var asked: [ModelToolRequest] = []
        var reply = ""
        try await ModelPromptStream.send(
            messages: [.init(role: .user, content: "Read notes.txt in my folder and tell me the code word.")], to: endpoint,
            tools: ModelTools.definitions(folders: [root]),
            runTool: { asked.append($0); return await session.run($0, context: context) },
            onText: { reply += $0 })
        print("LIVE tool calls: \(asked)\nLIVE reply: \(reply)")
        #expect(asked.contains { $0.name == "read_file" }, "calls: \(asked)")
        #expect(reply.uppercased().contains("PAPAYA"), "reply: \(reply)")
    }
}
