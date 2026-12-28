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

        /// The review after an Undo: the report with Apply Again, the undone files listed again with their warnings, and the history.
        @Test func agentReviewAndHistory() async throws {
            let parent = try ChatAgentFixture.folder()
            defer { try? FileManager.default.removeItem(at: parent) }
            let source = parent.appendingPathComponent("shop"), fm = FileManager.default
            try fm.moveItem(at: try ChatAgentFixture.folder(["src/cart.ts": "one\n", "old.ts": "x\n"]), to: source)
            try (Data([0xFF, 0xD8]) + Data(count: 48_000)).write(to: source.appendingPathComponent("logo.png"))
            let session = ChatAgentSession(container: FakeChatAgentContainer(), root: parent.appendingPathComponent("root"), protected: [])
            session.trash = ChatAgentFixture.trash(in: parent)
            let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), agent: session)
            store.newChat()
            await session.start(folder: source, conversation: store.chat.appendUser("Tidy the shop", modelID: "local", attachments: [], documents: []))
            let work = try #require(session.workspace?.work)
            try "two\n".write(to: work.appendingPathComponent("src/cart.ts"), atomically: true, encoding: .utf8)
            try "tiny".write(to: work.appendingPathComponent("logo.png"), atomically: true, encoding: .utf8)
            try fm.removeItem(at: work.appendingPathComponent("old.ts"))
            await session.endTurn()
            await session.apply()
            let id = try #require(session.report?.record)
            await session.restore(id, undo: true)
            let bar = await RenderHarness.render(ChatAgentBar(store: store).padding(Space.page), name: "models-agent-undone",
                                                 size: CGSize(width: 760, height: 420), compositeAppKitControls: false)
            #expect(bar.inkRatio > 0.02)
            ViewText(ChatAgentBar(store: store), "undone").expect(shows: ["Apply Again", "src/cart.ts", "old.ts", "logo.png"])
            await session.change { $0.toolchain = .node; $0.memoryGiB = 2 }
            let setup = await RenderHarness.render(ChatAgentBar(store: store).padding(Space.page), name: "models-agent-setup",
                                                   size: CGSize(width: 760, height: 420), compositeAppKitControls: false)
            #expect(setup.inkRatio > 0.02)
            let narrow = await RenderHarness.render(ChatAgentBar(store: store).padding(Space.page), name: "models-agent-narrow",
                                                    size: CGSize(width: 480, height: 420), compositeAppKitControls: false)
            #expect(narrow.inkRatio > 0.02)
            let refusing = ChatAgentSession(container: FakeChatAgentContainer(), root: parent.appendingPathComponent("other"), protected: [source])
            let refusedStore = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), agent: refusing)
            refusedStore.newChat()
            await refusing.start(folder: source, conversation: refusedStore.chat.appendUser("Hi", modelID: "local", attachments: [], documents: []))
            #expect(refusing.needsAnotherFolder && !session.needsAnotherFolder)
            let refused = await RenderHarness.render(ChatAgentBar(store: refusedStore).padding(Space.page), name: "models-agent-refused",
                                                     size: CGSize(width: 760, height: 200), compositeAppKitControls: false)
            #expect(refused.inkRatio > 0.02)
            ViewText(ChatAgentBar(store: refusedStore), "refused").expect(shows: ["Agent could not start", "Choose Folder…"])
            let history = await RenderHarness.render(ChatAgentHistory(agent: session, selected: id), name: "models-agent-history",
                                                     size: CGSize(width: Control.listPopover.width, height: 330), compositeAppKitControls: false)
            #expect(history.inkRatio > 0.02)
            ViewText(ChatAgentHistory(agent: session, selected: id), "history").expect(shows: ["shop", "undone", "Apply Again", "Put 3 files back"])
        }
    }
}
