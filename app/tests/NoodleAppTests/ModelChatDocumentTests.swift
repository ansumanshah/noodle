import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import NoodleApp
import NoodleCore
import NoodleModels

@MainActor @Suite struct ModelChatDocumentTests {
    private func pdf(_ text: String?) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        if let text {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 18)]))
            context.textPosition = CGPoint(x: 20, y: 100)
            CTLineDraw(line, context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func plainTextIsExtractedAndBinaryRejected() throws {
        let document = try ModelDocumentText.extract(data: Data("a,b\n1,2\n".utf8), name: "t.csv")
        #expect(document.text == "a,b\n1,2\n" && document.pages == nil && !document.truncated)
        #expect(throws: (any Error).self) { try ModelDocumentText.extract(data: Data([0x89, 0x50, 0, 0x47]), name: "x.png") }
        #expect(throws: (any Error).self) { try ModelDocumentText.extract(data: Data([0xFF, 0xFE, 0xFD]), name: "x.bin") }
        #expect(throws: (any Error).self) { try ModelDocumentText.extract(data: Data("  \n".utf8), name: "empty.txt") }
    }

    @Test func pdfTextAndPageCount() throws {
        let document = try ModelDocumentText.extract(data: try pdf("Hello noodles"), name: "a.pdf")
        #expect(document.pages == 1 && document.text.contains("Hello noodles"))
    }

    @Test func scannedPdfIsRejectedWithAClearMessage() throws {
        do {
            _ = try ModelDocumentText.extract(data: try pdf(nil), name: "scan.pdf")
            Issue.record("expected a failure")
        } catch { #expect(error.localizedDescription.contains("Scanned")) }
    }

    @Test func longTextIsCutAtACharacterBoundary() throws {
        let text = String(repeating: "é", count: ModelDocumentText.maximumBytes)
        let document = try ModelDocumentText.extract(data: Data(text.utf8), name: "big.txt")
        #expect(document.truncated && document.text.utf8.count <= ModelDocumentText.maximumBytes)
        #expect(document.text.allSatisfy { $0 == "é" })
        #expect(document.detail.contains("shortened"))
    }

    @Test func layoutPutsDelimitedFilesBeforeThePrompt() {
        let docs = [ModelChatDocument(name: "a.md", text: "# A", pages: nil, truncated: false),
                    ModelChatDocument(name: "b.txt", text: "bee", pages: nil, truncated: true)]
        let text = ModelDocumentText.layout(prompt: "Summarise", documents: docs)
        #expect(text.hasPrefix("[File: a.md]\n# A\n[End of file: a.md]\n\n[File: b.txt]\nbee"))
        #expect(text.hasSuffix("[End of file: b.txt]\n\nSummarise"))
        #expect(text.contains("left out"))
        #expect(ModelDocumentText.layout(prompt: "Hi", documents: []) == "Hi")
        #expect(ModelDocumentText.layout(prompt: "", documents: docs.prefix(1).map { $0 }).hasSuffix("[End of file: a.md]"))
    }

    @Test func budgetShrinksLaterFilesFirstAndNilLeavesThemAlone() {
        let a = ModelChatDocument(name: "a", text: String(repeating: "x", count: 500), pages: nil, truncated: false)
        let b = ModelChatDocument(name: "b", text: String(repeating: "y", count: 500), pages: nil, truncated: false)
        #expect(ModelDocumentText.fit([a, b], promptBytes: 10, budget: nil) == [a, b])
        let fitted = ModelDocumentText.fit([a, b], promptBytes: 10, budget: 700)
        #expect(fitted[0] == a)
        #expect(fitted[1].truncated && fitted[1].text.utf8.count < 500)
        #expect(fitted.map(\.text.utf8.count).reduce(0, +) + 10 <= 700)
    }

    @Test func documentsPersistWithTheChatAndFeedHistoryContext() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-doc-tests.\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let doc = ModelChatDocument(name: "notes.md", text: "secret plan", pages: nil, truncated: false)
        let history = ModelChatHistory(home: home)
        let id = history.appendUser("What is the plan?", modelID: "m", documents: [doc])
        history.appendAssistant("A plan.", state: .completed, conversationID: id)
        history.flush()
        let reopened = ModelChatHistory(home: home)
        #expect(reopened.current?.messages.first?.documents == [doc])
        let messages = try #require(reopened.current?.requestMessages(fitting: "next", budget: 100_000))
        let endpoint = LocalModelEndpoint(model: "local", baseURL: URL(string: "http://127.0.0.1:11345/v1")!, apiKey: "fixture")
        let body = try #require(try ModelPromptStream.request(messages: messages, to: endpoint).httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let first = try #require((object["messages"] as? [[String: Any]])?.first?["content"] as? String)
        #expect(first.contains("secret plan") && first.hasSuffix("What is the plan?"))
        let raw = try String(contentsOf: home.appendingPathComponent("models/chat-history.json"), encoding: .utf8)
        #expect(!raw.contains(home.path))
    }

    @Test func editTruncatesTheMessageAndEverythingAfterIt() throws {
        let history = ModelChatHistory()
        let id = history.appendUser("first", modelID: "m")
        history.appendAssistant("one", state: .completed, conversationID: id)
        history.appendUser("second", modelID: "m")
        history.appendAssistant("two", state: .completed, conversationID: id)
        let second = try #require(history.current?.messages[2])
        history.truncate(from: second.id, in: id)
        #expect(history.current?.messages.map(\.content) == ["first", "one"])
        #expect(ModelMessageAction.available(role: .user, isLast: false).contains(.edit))
    }

    @Test func searchMatchesTitleAndMessagesIgnoringCaseAndDiacritics() {
        let cafe = ModelConversation(title: "Trip", messages: [.init(role: .user, content: "Best café in town?")])
        let other = ModelConversation(title: "NOODLES", messages: [.init(role: .user, content: "ramen")])
        let all = [cafe, other]
        #expect(ModelChatSearch.filter(all, query: "CAFE").map(\.id) == [cafe.id])
        #expect(ModelChatSearch.filter(all, query: "noodles").map(\.id) == [other.id])
        #expect(ModelChatSearch.filter(all, query: "  ").count == 2)
        #expect(ModelChatSearch.filter(all, query: "zzz").isEmpty)
    }
}
