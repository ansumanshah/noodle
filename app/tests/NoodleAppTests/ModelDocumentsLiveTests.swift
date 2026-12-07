import AppKit
import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// Documents, edit and search against a real running model. Opt-in:
/// `noodle model start <id>; noodle model endpoint --json > /tmp/ep.json; NOODLE_LIVE_ENDPOINT=/tmp/ep.json swift test --filter ModelDocumentsLiveTests`
@MainActor struct ModelDocumentsLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_LIVE_ENDPOINT"] != nil), .timeLimit(.minutes(5)))
    func documentsEditAndSearchWithARealModel() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["NOODLE_LIVE_ENDPOINT"])
        let endpoint = try JSONDecoder().decode(LocalModelEndpoint.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-live-docs.\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let history = ModelChatHistory(home: home)

        // Facts that exist only in the files, so a correct answer proves the model read them.
        let pdf = try ModelDocumentText.extract(data: Self.pdf("Field notes. The warehouse door code is AMBER-4471."), name: "notes.pdf")
        let code = try ModelDocumentText.extract(data: Data("func vatRate() -> Double { 0.185 }\n".utf8), name: "tax.swift")
        #expect(pdf.pages == 1)

        func ask(_ prompt: String, documents: [ModelChatDocument] = []) async throws -> String {
            let text = ModelDocumentText.layout(prompt: prompt, documents: documents)
            let context = history.current?.requestMessages(fitting: text) ?? []
            let id = history.appendUser(prompt, modelID: endpoint.model, documents: documents)
            var reply = ""
            try await ModelPromptStream.send(messages: context + [.init(role: .user, content: text)], to: endpoint) { reply += $0 }
            history.appendAssistant(reply, state: .completed, conversationID: id)
            return reply
        }

        let door = try await ask("What is the warehouse door code? Answer with the code only.", documents: [pdf, code])
        #expect(door.contains("AMBER-4471"), "reply: \(door)")
        // The second turn has no attachment: the files must come from history.
        let rate = try await ask("What number does vatRate() return? Answer with the number only.")
        #expect(rate.contains("0.185"), "reply: \(rate)")

        // Edit the second question: it and everything after it go, then a new reply.
        let conversation = try #require(history.current)
        let second = try #require(conversation.messages.last { $0.role == .user })
        history.truncate(from: second.id, in: conversation.id)
        #expect(history.current?.messages.count == 2)
        let file = try await ask("Which file name holds the door code? Answer with the file name only.")
        #expect(file.lowercased().contains("notes.pdf"), "reply: \(file)")
        #expect(history.current?.messages.count == 4)

        #expect(ModelChatSearch.filter(history.conversations, query: "amber-4471").count == 1)
        #expect(ModelChatSearch.filter(history.conversations, query: "nothing like this").isEmpty)
    }

    private static func pdf(_ line: String) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 12)]).draw(at: CGPoint(x: 20, y: 100))
        NSGraphicsContext.current = nil
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
