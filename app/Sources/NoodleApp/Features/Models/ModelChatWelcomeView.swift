import SwiftUI
import NoodleModels

/// The one next step in an empty chat. It changes with state and disappears once the model runs.
enum ModelChatStep {
    case download(LocalModel)
    case downloading(LocalModel, LocalModelPullProgress?, cancelling: Bool)
    case start(LocalModel)
    case starting(LocalModel, LocalModelLoad?)

    var key: String {
        switch self {
        case .download: "download"
        case .downloading: "downloading"
        case .start: "start"
        case .starting: "starting"
        }
    }
}

/// The empty conversation: a greeting and at most one next-step card, centred as one group.
struct ModelChatWelcomeView: View {
    let ready: Bool
    let step: ModelChatStep?
    let openLibrary: () -> Void
    var act: () -> Void = {}
    var cancel: () -> Void = {}

    var body: some View {
        VStack(spacing: Space.s) {
            Text(ready ? "What’s on your mind?" : "Your models. On your Mac.")
                .font(.system(size: 30, weight: .semibold))
                .tracking(-0.4)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
            if ready {
                Text("Send a message to your local model.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 400)
            }
            if let step {
                ModelChatStepCard(step: step, act: act, cancel: cancel)
                    .padding(.top, Space.m)
                    .transition(.opacity)
            } else if !ready {
                Button(action: openLibrary) { Label("Browse Library", systemImage: "square.stack.3d.up.fill") }
                    .buttonStyle(.neutralAction)
                    .padding(.top, Space.m)
            }
        }
        .padding(.horizontal, Space.page)
        .padding(.bottom, Space.page)
        .frame(maxWidth: .infinity)
        .motion(Motion.standard, value: ready)
        .motion(Motion.standard, value: step?.key)
    }
}

private struct ModelChatStepCard: View {
    let step: ModelChatStep
    let act: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            switch step {
            case .download(let model):
                row(model, detail: detail(model)) { button("Download", "arrow.down") }
                if model.backend == .mlx {
                    Text("The first start sets things up. Allow a few GB of free disk space.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .start(let model):
                row(model, detail: Text("Ready to chat once it starts.")) {
                    Button("Start", systemImage: "play.fill", action: act)
                        .buttonStyle(ControlButtonStyle(tint: Status.running)).keyboardShortcut(.defaultAction)
                }
            case .starting(let model, let load):
                let stage = load?.line(bytes: model.bytes) ?? String(localized: "Starting…")
                row(model, detail: Text(verbatim: stage)) {
                    if load?.fraction == nil { ProgressView().controlSize(.small) }
                }
                .contentTransition(.numericText())
                .motion(Motion.snappy, value: stage)
                if let fraction = load?.fraction {
                    ModelProgressBar(fraction: fraction)
                        .accessibilityLabel("Model loading")
                        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
                }
            case .downloading(let model, let progress, let cancelling):
                let fraction = progress.flatMap(ModelLibraryPolicy.transferFraction)
                let percent = fraction.map { " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? ""
                row(model, title: String(localized: "Downloading \(model.name)\(percent)"), detail: Text(ModelLibraryPolicy.size(model.bytes))) {
                    Button(cancelling ? "Cancelling…" : "Cancel", action: cancel)
                        .buttonStyle(.neutralAction).disabled(cancelling)
                }
                if let fraction {
                    ModelProgressBar(fraction: fraction)
                        .accessibilityLabel("Model download")
                        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        }
        .cardSurface(tinted: false)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("models-next-step")
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Button(action: act) { Label(title, systemImage: symbol) }
            .buttonStyle(.primaryAction)
            .keyboardShortcut(.defaultAction)
    }

    private func row<Trailing: View>(_ model: LocalModel, title: String? = nil, detail: Text,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? model.name).font(.headline)
                detail.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Space.m)
            trailing()
        }
    }

    private func detail(_ model: LocalModel) -> Text {
        let size = Text(verbatim: [ModelLibraryPolicy.size(model.bytes), model.license?.label].compactMap { $0 }.joined(separator: " · "))
        guard let fit = ModelLibraryPolicy.fit(model) else { return size }
        return Text("\(size) · \(Text(fit.label))")
    }
}

/// Live state of the request in flight, and the last request's numbers as monospaced stat pills.
struct ModelChatGenerationStatus: View {
    let store: ModelsPageStore

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if store.activity == .prompt {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                        Text(Self.status(store.response.state, waitingForMemory: store.waitingForMemory,
                                         asking: store.tools.pendingApproval != nil || (store.agentOn && store.agent.pending != nil)))
                    }
                } else if store.response.state == .cancelled {
                    Label("Response cancelled", systemImage: "stop.circle")
                } else if store.response.state == .failed {
                    Label("Response interrupted", systemImage: "exclamationmark.circle")
                        .foregroundStyle(Status.errorInk)
                }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .transition(.opacity)
            Spacer(minLength: 0)
            if store.activity != .prompt, let line = store.generationMetrics?.speedLine {
                Text(line).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 6)
        .motion(Motion.snappy, value: store.activity == .prompt)
    }

    /// A step that asks comes before "Responding": the model has often written something by then.
    static func status(_ state: ModelPromptResponse.State, waitingForMemory: Bool, asking: Bool) -> LocalizedStringResource {
        if state == .cancelling { return "Cancelling response…" }
        if asking { return "Waiting for your OK…" }
        if state == .receiving { return "Responding…" }
        return waitingForMemory ? "Waiting for memory…" : "Waiting for the model…"
    }
}
