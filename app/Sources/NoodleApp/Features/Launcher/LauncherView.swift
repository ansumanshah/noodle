import SwiftUI

/// The panel borrows the list popover's size; the rest are spacing tokens.
enum LauncherMetrics {
    static let width = Control.listPopover.width
    static let transcriptLimit = Control.listPopover.height
    /// Room around the card for its shadow.
    static let margin = Space.xl
    /// The window never resizes: the card springs inside it and clear pixels pass clicks through.
    static let window = NSSize(width: width + margin * 2, height: transcriptLimit + Control.height * 6)
    static let topInset: CGFloat = 0.2
}

struct LauncherView: View {
    @Bindable var model: LauncherModel
    var openInChat: () -> Void
    var openLibrary: () -> Void
    @State private var transcriptHeight: CGFloat = 0
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = model.state.visible
        card
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.96, anchor: .top)
            .motion(Motion.snappy, value: shown)
            .padding(LauncherMetrics.margin)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(\.productTone, WorkspaceStyle.models)
            .buttonStyle(.neutralAction)
            .onChange(of: shown) { _, now in focused = now }
            .onAppear { focused = true }
    }

    private var height: CGFloat { model.turns.isEmpty ? 0 : min(transcriptHeight, LauncherMetrics.transcriptLimit) }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            TextField("Ask anything", text: $model.input)
                .textFieldStyle(.plain)
                .font(.title2)
                .focused($focused)
                .onSubmit { Task { await model.submit(); focused = true } }
                .accessibilityLabel("Question")
            if !model.turns.isEmpty {
                LauncherTranscript(model: model, height: $transcriptHeight)
                    .frame(height: height)
            }
            notice
            footer
        }
        .padding(Space.panel)
        .frame(width: LauncherMetrics.width)
        .background(WorkspaceStyle.content, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .strokeBorder(WorkspaceStyle.models.border, lineWidth: Control.hairline))
        .shadow(color: .black.opacity(0.14), radius: Space.panel, y: Space.xxs)
        .motion(Motion.standard, value: height)
        .motion(Motion.standard, value: model.state.screen)
        .motion(Motion.standard, value: model.blocked)
    }

    @ViewBuilder private var notice: some View {
        switch model.state.screen {
        case .noModel:
            // A start that failed says why, above the button to try again.
            if let problem = model.store.problem { Text(problem.detail).foregroundStyle(Status.errorInk).textSelection(.enabled) }
            HStack(spacing: Control.gap) {
                if model.starting {
                    ProgressView().controlSize(.small)
                    Text("Starting \(model.modelName ?? "")…")
                } else if let name = model.startable?.name {
                    Text("No model is running.")
                    Spacer()
                    Button("Start \(name)") { Task { await model.startModel() } }.buttonStyle(.primaryAction)
                } else {
                    Text("No model is installed yet.")
                    Spacer()
                    Button("Get a Model", action: openLibrary).buttonStyle(.primaryAction)
                }
            }
        case .error(let message):
            Text(message).foregroundStyle(Status.errorInk).textSelection(.enabled)
        default:
            EmptyView()
        }
        switch model.blocked {
        case .answering: Text("Wait for the answer to finish, or press Stop, then open it in Chat.").foregroundStyle(.secondary)
        case .chatReplying: Text("Models chat is still replying. Try again when it finishes.").foregroundStyle(.secondary)
        case nil: EmptyView()
        }
    }

    private var footer: some View {
        HStack(spacing: Control.gap) {
            Text(model.modelName ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if model.state.isStreaming { Button("Stop") { model.stop() } }
            if !model.turns.isEmpty {
                Button("New") { model.clear(); focused = true }.help("⌘N")
                Button("Open in Chat", action: openInChat).help("⌘↩")
            }
        }
    }
}
