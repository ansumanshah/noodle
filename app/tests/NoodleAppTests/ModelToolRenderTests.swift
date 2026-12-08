import SwiftUI
import Testing
@testable import NoodleApp

extension RenderTests {
    /// A chat turn that used tools: a collapsed card, an expanded card, a failed card, and a write waiting for approval.
    @MainActor @Suite struct ModelToolRenderTests {
        @Test func toolCardsAndApproval() async {
            let read = ModelToolCall(id: "read", name: "read_web_page", arguments: #"{"url":"https://example.com"}"#, state: .done,
                                     summary: "Read example.com · 12 KB")
            let list = ModelToolCall(id: "list", name: "list_folder", arguments: #"{"path":"Notes"}"#, state: .done,
                                     summary: "Listed Notes · 3 items", detail: "Ideas.md\nPlans/\nTodo.txt")
            let failed = ModelToolCall(id: "fail", name: "read_file", arguments: #"{"path":"../secret"}"#, state: .failed,
                                       summary: "That path is outside the folders you added to this chat.")
            let messages = [
                ModelChatMessage(role: .user, content: "Summarise example.com and put the notes in Todo.txt"),
                ModelChatMessage(role: .assistant, content: "Example.com is a placeholder page for documentation.", state: .completed,
                                 tools: [read, list, failed]),
            ]
            let approval = ModelToolApproval(id: "write", path: "/Users/me/Notes/Todo.txt", folder: "/Users/me/Notes",
                                             diff: "- buy milk\n+ buy oat milk\n+ read example.com", creates: false)
            let view = VStack(spacing: Space.s) {
                ModelChatTranscriptView(conversationID: nil, messages: messages, liveText: "", fallbackText: "", receiving: false,
                                        tools: ModelToolState(expanded: ["list"]))
                ModelToolApprovalCard(approval: approval) { _ in }
                ModelToolFolderChips(folders: ["/Users/me/Notes"]) { _ in }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(Space.page)
            let result = await RenderHarness.render(view, name: "models-tool-cards", size: CGSize(width: 720, height: 620),
                                                    compositeAppKitControls: false)
            #expect(result.inkRatio > 0.02, "models-tool-cards rendered blank: \(result.png.path)")
        }
    }
}
