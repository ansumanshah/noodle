import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// What happens to a reply's tool calls after the turn: sent back to the model, and cleaned up with their message.
@MainActor struct ModelHistoryToolTests {
    private func wire(_ conversation: ModelConversation) throws -> [[String: Any]] {
        let data = try JSONEncoder().encode(conversation.requestMessages)
        return try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    /// Arguments cut at 2,000 characters stop being JSON, and servers parse them, so they go back as "{}".
    @Test(arguments: [#"{"path":"a.txt"}"#, #"{"path":""# + String(repeating: "x", count: 3000) + #""}"#])
    func pastToolCallsGoBackToTheModel(arguments: String) throws {
        let call = ModelToolCall(id: "c1", name: "read_file", arguments: arguments, state: .done, summary: "Read a.txt", detail: "hello")
        let conversation = ModelConversation(messages: [
            .init(role: .user, content: "Read it"),
            .init(role: .assistant, content: "It says hello.", state: .completed, tools: [call]),
        ])
        let messages = try wire(conversation)
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "tool", "assistant"])
        let calls = try #require(messages[1]["tool_calls"] as? [[String: Any]])
        let sent = try #require((calls.first?["function"] as? [String: Any])?["arguments"] as? String)
        #expect(sent == (arguments.count > 2000 ? "{}" : arguments))
        #expect(messages[2]["tool_call_id"] as? String == "c1" && messages[2]["content"] as? String == "hello")
    }

    /// Undo files hold the previous contents of the user's files; they go when the reply that made them goes.
    @Test(arguments: [true, false])
    func removingAReplyDeletesItsUndoFile(truncate: Bool) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("history-undo-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let history = ModelChatHistory(home: home)
        let chat = history.appendUser("Write it", modelID: "m")
        history.appendAssistant("Done.", state: .completed, conversationID: chat,
                                tools: [ModelToolCall(id: "c1", name: "write_file", arguments: "{}", state: .done, summary: "Wrote")])
        let folder = ModelToolSession.undoFolder(home: home)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let undo = ModelToolSession.undoFile("c1", in: folder)
        try Data("{}".utf8).write(to: undo)

        let question = try #require(history.conversations.first?.messages.first?.id)
        if truncate { history.truncate(from: question, in: chat) } else { history.deleteMessage(question, in: chat) }
        #expect(!FileManager.default.fileExists(atPath: undo.path))
    }
}
