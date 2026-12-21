import Foundation
import Testing
@testable import NoodleApp

@MainActor @Suite struct ModelChatOrganizeTests {
    @Test func exportUsesRoleHeadingsNamesAttachmentsAndKeepsCode() {
        let chat = ModelConversation(title: "Sort a list", messages: [
            .init(role: .user, content: "Sort this", attachments: ["a1.jpg"],
                  documents: [.init(name: "notes.pdf", text: "x", pages: 1, truncated: false)]),
            .init(role: .assistant, content: "Use:\n```swift\nlet s = a.sorted()\n```", state: .completed),
        ])
        let text = ModelChatExport.markdown(chat)
        #expect(text.hasPrefix("# Sort a list\n"))
        #expect(text.contains("## You\n\n_Attached: a1.jpg, notes.pdf_\n\nSort this"))
        #expect(text.contains("## Assistant\n\nUse:\n```swift\nlet s = a.sorted()\n```"))
        #expect(ModelChatExport.fileName(ModelConversation(title: "a/b: c")) == "a-b- c.md")
    }

    @Test func oldSavedChatsDecodeAsUnpinned() throws {
        let json = #"[{"id":"\#(UUID())","title":"Old","messages":[],"updatedAt":0}]"#
        let saved = try JSONDecoder().decode([ModelConversation].self, from: Data(json.utf8))
        #expect(saved.first?.pinned == nil && saved.first?.title == "Old")
    }

    @Test func pinnedChatsAreNeverTrimmed() {
        let history = ModelChatHistory()
        var ids: [UUID] = []
        for index in 0..<ModelChatHistory.maximumConversations {
            history.beginNewConversation()
            ids.append(history.appendUser("pinned \(index)", modelID: "m\(index)"))
            history.setPinned(true, ids[index])
        }
        history.beginNewConversation()
        let fresh = history.appendUser("new", modelID: "other")
        #expect(history.conversations.count == ModelChatHistory.maximumConversations + 1)
        #expect(history.conversations.contains { $0.id == fresh })
    }

    @Test func capOnLoadKeepsOldPinnedChats() {
        var list = (0..<(ModelChatHistory.maximumConversations + 5)).map { _ in ModelConversation() }
        list[list.count - 1].pinned = true
        let kept = ModelChatHistory.cappedKeepingPinned(list)
        #expect(kept.count == ModelChatHistory.maximumConversations + 1)
        #expect(kept.contains { $0.id == list[list.count - 1].id })
    }

    @Test func renamedDraftKeepsItsNameOnFirstSend() throws {
        let history = ModelChatHistory()
        history.beginNewConversation()
        let id = try #require(history.selectedID)
        history.rename(id, to: "Taxes")
        history.appendUser("hello", modelID: "m")
        #expect(history.current?.title == "Taxes")
    }

    @Test func pinnedChatsListFirstAndRenameSticks() {
        let history = ModelChatHistory()
        let first = history.appendUser("one", modelID: "m")
        history.appendAssistant("a", state: .completed, conversationID: first)
        history.beginNewConversation()
        let second = history.appendUser("two", modelID: "m2")
        #expect(history.conversations.first?.id == second)
        history.setPinned(true, first)
        #expect(history.conversations.first?.id == first)
        history.appendAssistant("b", state: .completed, conversationID: second)
        #expect(history.conversations.first?.id == first, "a newer chat does not pass a pinned one")
        history.rename(first, to: "  My   plan ")
        history.rename(first, to: "   ")
        #expect(history.conversations.first?.title == "My plan")
    }
}
