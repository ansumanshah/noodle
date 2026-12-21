import SwiftUI

/// The chat's own transcript view, so streaming, Markdown, code panels and selection match the Models chat.
struct LauncherTranscript: NSViewRepresentable {
    let model: LauncherModel
    @Binding var height: CGFloat

    func makeNSView(context: Context) -> ModelChatScrollView { ModelChatScrollView() }

    func updateNSView(_ view: ModelChatScrollView, context: Context) {
        view.onAction = { [model] action, message in Task { await model.act(action, on: message) } }
        view.onThink = { [model] key in model.expanded.formSymmetricDifference([key]) }
        let live = ModelReasoning(model.response.text)
        view.apply(conversationID: model.conversationID, messages: model.turns, liveText: live.answer, fallbackText: "",
                   receiving: model.state.isStreaming, tools: .init(expanded: model.expanded),
                   reasoning: .init(text: live.reasoning, thinking: live.thinking, seconds: model.response.thinkingElapsed))
        Task { @MainActor in
            guard let container = view.transcript.textContainer, let manager = view.transcript.layoutManager,
                  view.contentSize.width > 0 else { return }
            manager.ensureLayout(for: container)
            let content = ceil(manager.usedRect(for: container).maxY + view.transcript.textContainerInset.height * 2)
            if abs(content - height) > 0.5 { height = content }
        }
    }
}
