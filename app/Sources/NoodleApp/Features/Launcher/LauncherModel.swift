import Foundation
import NoodleModels
import Observation

// shortcut: lost if the app relaunches as the menu bar copy; save drafts to chat history if people miss it.
/// The launcher's conversation. It stays in memory until it is opened in the Models chat.
@MainActor @Observable
final class LauncherModel {
    typealias Operation = @MainActor ([LocalModelChat.Message], @escaping @MainActor (String) -> Void) async throws -> Void

    let store: ModelsPageStore
    var state = LauncherState()
    var input = ""
    private(set) var turns: [ModelChatMessage] = []
    private(set) var response = ModelPromptResponse()
    /// Opened reasoning blocks.
    var expanded: Set<String> = []
    enum Blocked { case answering, chatReplying }
    /// Why the last Open in Chat did nothing.
    private(set) var blocked: Blocked?
    private(set) var conversationID = UUID()
    /// The chat this conversation was last copied to, and how many turns it holds.
    @ObservationIgnored private var exported: (id: UUID, count: Int)?
    @ObservationIgnored private let operation: Operation

    init(store: ModelsPageStore, operation: Operation? = nil) {
        self.store = store
        self.operation = operation ?? { messages, onText in
            try await ModelPromptStream.send(messages: messages, to: try await store.endpoint(), onText: onText)
        }
    }

    var modelName: String? {
        let id = store.status.phase == .ready ? store.status.model : store.selectedModel?.id
        return store.models.first { $0.id == id }?.name ?? id
    }

    /// The model a Start button would start.
    var startable: LocalModel? { store.selectedModel.flatMap { $0.installed ? $0 : nil } }

    var starting: Bool { if case .command(.start) = store.activity { true } else { false } }

    func refresh() async {
        if store.hasLoaded { await store.pollStatus() } else { await store.refresh() }
        if store.hasLoaded { state.model(ready: store.status.phase == .ready) }
    }

    func startModel() async {
        guard let model = startable else { return }
        await store.perform(.start(model.id))
        state.model(ready: store.status.phase == .ready)
        await submit()
    }

    func submit() async {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state.submit(prompt) else { return }
        input = ""
        blocked = nil
        let history = ModelConversation(messages: turns).requestMessages(fitting: prompt)
        turns.append(.init(role: .user, content: prompt))
        let id = conversationID, response = response, operation = operation
        await response.run { onText in try await operation(history + [.init(role: .user, content: prompt)], onText) }
        // Cleared while streaming: this answer belongs to a conversation that is gone.
        guard id == conversationID else { return }
        if !response.text.isEmpty {
            let outcome: ModelChatMessage.State = switch response.state {
            case .completed: .completed
            case .cancelled: .cancelled
            default: .failed
            }
            turns.append(.init(role: .assistant, content: response.text, state: outcome, thinkingSeconds: response.thoughtSeconds))
        }
        state.finish(failure: response.failure)
        blocked = nil
        if response.failure != nil, !store.demo { await refresh() }
    }

    func stop() { response.cancel() }

    func clear() {
        response.cancel()
        response = ModelPromptResponse()
        conversationID = UUID()
        turns = []
        input = ""
        expanded = []
        exported = nil
        blocked = nil
        state.clear()
    }

    /// Delete, Edit and Regenerate from the transcript's hover icons; Copy is handled there.
    func act(_ action: ModelMessageAction, on message: ModelChatMessage) async {
        guard !state.isStreaming, var index = turns.firstIndex(where: { $0.id == message.id }) else { return }
        exported = nil
        if action == .regenerate, index > 0 { index -= 1 }
        let prompt = turns[index].content
        if action == .delete {
            let pair = turns[index].role == .user && turns.indices.contains(index + 1) && turns[index + 1].role == .assistant
            turns.removeSubrange(index...(pair ? index + 1 : index))
            return
        }
        turns.removeSubrange(index...)
        input = prompt
        if action == .regenerate { await submit() }
    }

    /// Copies the conversation into the Models chat and selects it there. Nil, with the reason, while either is replying.
    func export() -> UUID? {
        guard !turns.isEmpty else { return nil }
        guard !state.isStreaming, !store.busy else {
            blocked = state.isStreaming ? .answering : .chatReplying
            return nil
        }
        let chat = store.chat
        var done = 0
        if let exported, chat.conversations.contains(where: { $0.id == exported.id }) {
            store.selectConversation(exported.id)
            done = exported.count
        } else {
            store.newChat()
        }
        var id = chat.selectedID
        for message in turns.dropFirst(done) {
            if message.role == .user {
                id = chat.appendUser(message.content, modelID: store.status.model)
            } else if let id {
                chat.appendAssistant(message.content, state: message.state ?? .completed, conversationID: id,
                                     thinkingSeconds: message.thinkingSeconds)
            }
        }
        guard let id else { return nil }
        exported = (id, turns.count)
        return id
    }
}
