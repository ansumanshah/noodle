import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Chats listed under the Chat row, newest first, the way Compose lists its projects.
struct SidebarChats: View {
    let store: ModelsPageStore
    let tone: WorkspaceStyle.Tone
    /// The selected chat, or nil when the route is not Chat.
    let selectedID: UUID?
    @Binding var showsAll: Bool
    /// Rows before "Show all", so Create, Library, Apps and Connections stay in reach.
    var limit = Self.visibleLimit
    let open: (UUID) -> Void
    let delete: (UUID) -> Void

    @State private var query = ""
    @State private var renaming: UUID?
    @State private var newName = ""
    @State private var exportError: String?

    static let visibleLimit = 5
    /// The limit for a short sidebar, where five chats would push Connections out of view at the minimum window.
    static let compactLimit = 3

    /// The chats the sidebar shows: the newest few plus the selected one, or all of them.
    static func visible(_ conversations: [ModelConversation], selected: UUID?, showsAll: Bool,
                        limit: Int = visibleLimit) -> [ModelConversation] {
        guard !showsAll, conversations.count > limit else { return conversations }
        let newest = Array(conversations.prefix(limit))
        guard let selected, !newest.contains(where: { $0.id == selected }),
              let chosen = conversations.first(where: { $0.id == selected }) else { return newest }
        return newest + [chosen]
    }

    var body: some View {
        let all = store.chat.conversations
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let conversations = ModelChatSearch.filter(all, query: query)
        if !all.isEmpty {
            SearchField(prompt: String(localized: "Search chats"), text: $query)
                .padding(.leading, Space.m).listRowSeparator(.hidden)
        }
        if searching, conversations.isEmpty {
            Text("No chats match").font(.callout).foregroundStyle(.secondary)
                .padding(.leading, 36).listRowSeparator(.hidden)
        }
        ForEach(searching ? conversations : Self.visible(conversations, selected: store.chat.selectedID, showsAll: showsAll, limit: limit)) { conversation in
            let id = SidebarView.conversationID(conversation.id)
            SidebarRow(title: conversation.title, symbol: conversation.pinned == true ? "pin" : "bubble.left", tone: tone,
                       selected: selectedID == conversation.id, nested: true,
                       detail: conversation.updatedAt.formatted(.relative(presentation: .named))) {
                open(conversation.id)
            }
            .disabled(store.busy)
            .contextMenu {
                Button(conversation.pinned == true ? "Unpin" : "Pin", systemImage: conversation.pinned == true ? "pin.slash" : "pin") {
                    store.chat.setPinned(conversation.pinned != true, conversation.id)
                }
                Button("Rename…", systemImage: "pencil") { newName = conversation.title; renaming = conversation.id }
                Button("Export as Markdown…", systemImage: "square.and.arrow.up") { export(conversation) }
                Divider()
                Button("Delete Conversation…", systemImage: "trash", role: .destructive) { delete(conversation.id) }
            }
            .alert("Rename chat", isPresented: Binding(get: { renaming == conversation.id }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Rename") { store.chat.rename(conversation.id, to: newName) }
                Button("Cancel", role: .cancel) {}
            }
            .accessibilityAction(named: "Delete conversation") { delete(conversation.id) }
            .id(id)
        }
        if let exportError {
            Text(exportError).font(.callout).foregroundStyle(.secondary).padding(.leading, 36).listRowSeparator(.hidden)
        }
        if !searching, conversations.count > limit {
            Button(showsAll ? "Show fewer" : "Show all \(conversations.count)") { Motion.animate { showsAll.toggle() } }
                .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                .padding(.leading, 36).listRowSeparator(.hidden)
        }
    }

    private func export(_ conversation: ModelConversation) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = ModelChatExport.fileName(conversation)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ModelChatExport.markdown(conversation).write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch { exportError = String(localized: "Could not export the chat: \(error.localizedDescription)") }
    }
}
