import AppKit
import Observation
import SwiftUI

enum ModelMessageAction {
    case copy, edit, regenerate, delete

    /// The actions a message offers: Regenerate only on the last assistant message, Edit only on user messages.
    static func available(role: ModelChatMessage.Role, isLast: Bool) -> [ModelMessageAction] {
        role == .user ? [.copy, .edit, .delete] : isLast ? [.copy, .regenerate, .delete] : [.copy, .delete]
    }

    var title: String {
        switch self {
        case .copy: String(localized: "Copy")
        case .edit: String(localized: "Edit")
        case .regenerate: String(localized: "Regenerate")
        case .delete: String(localized: "Delete")
        }
    }
}

@MainActor @Observable
final class ModelMessageActionsState {
    var visible = false
    var role: ModelChatMessage.Role = .user
    var canRegenerate = false
    /// Briefly true after Copy, so the icon can confirm it.
    var copied = false
    @ObservationIgnored var perform: (ModelMessageAction) -> Void = { _ in }
}

/// Plain icons that appear under the message being hovered. No menus, so no disclosure arrows.
struct ModelMessageActionsBar: View {
    let state: ModelMessageActionsState

    var body: some View {
        HStack(spacing: 0) {
            button(state.copied ? "Copied" : "Copy", state.copied ? "checkmark" : "square.on.square", .copy)
            if state.role == .user { button("Edit", "pencil", .edit) }
            if state.role == .assistant, state.canRegenerate { button("Regenerate", "arrow.trianglehead.clockwise", .regenerate) }
            button("Delete", "trash", .delete)
        }
        .padding(.horizontal, 2)
        .opacity(state.visible ? 1 : 0)
        .scaleEffect(state.visible ? 1 : 0.92, anchor: state.role == .user ? .topTrailing : .topLeading)
        .motion(Motion.snappy, value: state.visible)
        .allowsHitTesting(state.visible)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ action: ModelMessageAction) -> some View {
        Button { state.perform(action) } label: {
            // Small and light, so the row reads as a hint under the text rather than a toolbar.
            Image(systemName: symbol).font(.caption2.weight(.medium)).imageScale(.small)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).hoverFill(radius: Radius.control - 2, outset: 0)
        .help(title).accessibilityLabel(title)
    }
}

extension ModelsPageStore {
    /// The clip's saved transcript, or a fresh one that is saved on the message for the next retry.
    func transcript(of audio: ModelAudioClip, using transcribe: (ModelAudioClip) async throws -> String,
                    in conversationID: UUID) async throws -> String {
        var text = audio.transcript ?? ""
        if audio.transcript == nil { text = try await transcribe(audio) }
        chat.setTranscript(text, in: conversationID)
        return text
    }

    /// Regenerate and edit: drops the message and everything after it, then sends again. `edited` replaces the
    /// message's own text and attachments (edit and resend).
    func resend(_ messageID: UUID, text: String, edited: ModelAttachmentSet? = nil) async {
        // Same acceptance rules as `test`, checked first so an early bail-out loses nothing.
        guard !busy, let id = chat.current?.id, demo || status.phase == .ready,
              text.utf8.count <= ModelChatHistory.maximumConversationBytes / 2 else { return }
        // Read the images before truncating deletes their files; they are saved again with the new message.
        let original = chat.current?.messages.first { $0.id == messageID }
        var attachments = edited ?? chat.attachmentSet(original?.attachments ?? [])
        if edited == nil { attachments.documents = original?.documents ?? [] }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        // Reuse the transcript while the clip is the one that was transcribed.
        if attachments.audio?.transcript == nil, let transcript = original?.transcript,
           attachments.audio?.wav == chat.attachmentSet(original?.attachments ?? []).audio?.wav {
            attachments.audio?.transcript = transcript
        }
        chat.truncate(from: messageID, in: id)
        await test(text, attachments: attachments)
    }

    func deleteMessage(_ messageID: UUID) {
        guard !busy, let id = chat.current?.id else { return }
        chat.deleteMessage(messageID, in: id)
    }

    /// The assistant's instructions go first as the system message and count against the context budget.
    func systemPromptAndBudget() -> (system: String, budget: Int) {
        let system = assistants.assistant(chat.current?.assistantID).instructions
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = chat.current?.settings?.contextBudgetBytes ?? ModelConversation.contextBudgetBytes
        return (system, budget - system.utf8.count)
    }
}
