import SwiftUI

/// Above the composer: the Agent switch, and while it is on the folder, internet, approval level, Stop,
/// a waiting step and the review of changes.
struct ChatAgentBar: View {
    let store: ModelsPageStore

    private var agent: ChatAgentSession { store.agent }
    private var on: Bool { store.agentOn }
    private var running: Bool { on && store.activity == .prompt }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let pending = agent.pending, on { ChatAgentApprovalCard(pending: pending, decide: agent.decide) }
            if on, !running, !agent.changes.isEmpty || agent.report != nil { ChatAgentReview(store: store) }
            if let notice = agent.notice, on {
                Label(notice, systemImage: "gauge.with.dots.needle.100percent")
                    .font(.caption).foregroundStyle(Status.warning).fixedSize(horizontal: false, vertical: true)
            }
            controls
        }
        .padding(.horizontal, Space.xs)
        .motion(Motion.standard, value: agent.pending?.id)
        .motion(Motion.standard, value: agent.changes)
        .motion(Motion.snappy, value: on)
        // A reply ended: look for changes in the copy.
        .onChange(of: running) { _, now in if !now { Task { await agent.endTurn() } } }
    }

    private var controls: some View {
        HStack(spacing: Control.gap) {
            Toggle(isOn: Binding(get: { on || isStarting }, set: { store.setAgent($0) })) {
                Label("Agent", systemImage: "shippingbox")
            }
            .toggleStyle(.tintedSwitch)
            .disabled(store.demo || running)
            .help("Let the model run commands and edit files in a Linux container, on a copy of a folder")
            // The switch style draws no label of its own.
            Label("Agent", systemImage: "shippingbox").foregroundStyle(.secondary).accessibilityHidden(true)
            if on || isStarting { details }
            Spacer(minLength: 0)
            if running {
                Button("Stop", systemImage: "stop.fill") { store.stopAgentRun() }
                    .buttonStyle(.neutralAction).foregroundStyle(Status.stopped)
                    .help("End the reply and every command running in the container")
            }
        }
        .font(.caption)
    }

    private var isStarting: Bool { agent.phase == .starting && agent.conversationID == store.chat.current?.id }

    @ViewBuilder private var details: some View {
        switch agent.phase {
        case .starting:
            ProgressView().controlSize(.small)
            Text("Copying the folder and starting the container…").foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.error).lineLimit(2)
        case .ready, .off:
            Label(agent.folder?.lastPathComponent ?? "", systemImage: "folder")
                .lineLimit(1).truncationMode(.middle)
                .help("A copy of \(agent.folder?.path ?? ""), at /work in the container")
            Toggle(isOn: Binding(get: { agent.internet }, set: { value in Task { await agent.setInternet(value) } })) {
                Text("Internet")
            }
            .toggleStyle(.tintedSwitch)
            .disabled(running)
            .help("""
                Off: the container has no network. On: it can reach the internet, and also services on this Mac and your \
                local network, including the model server. Turning it on or off restarts the container; files stay.
                """)
            if agent.internet {
                Label("Internet on", systemImage: "globe").foregroundStyle(Status.warning)
                    .accessibilityLabel("The container can reach the internet")
            }
            if let left = agent.workspace?.secretsLeftOut, !left.isEmpty, !agent.includesSecrets {
                Button(left.count == 1 ? String(localized: "1 secret file left out") : String(localized: "\(left.count) secret files left out"),
                       systemImage: "key") { Task { await agent.includeSecrets() } }
                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(running)
                    .help("Left out of the copy: \(left.prefix(8).joined(separator: ", ")). Click to make a fresh copy that includes them.")
            }
            Picker("Approval", selection: Binding(get: { agent.level }, set: { agent.level = $0 })) {
                ForEach(ChatAgentApproval.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
        }
    }
}

/// A step waiting for Allow or Deny.
struct ChatAgentApprovalCard: View {
    let pending: ChatAgentPending
    let decide: (Bool) -> Void
    @Environment(\.productTone) private var tone

    private var title: LocalizedStringKey {
        switch pending.action {
        case .write: "Write this file in the copy?"
        case .run: "Run this command in the container?"
        case .read, .list: "Allow this step?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(title, systemImage: "hand.raised").font(.callout.weight(.semibold)).foregroundStyle(tone.ink)
            if case .run = pending.action {
                Text(pending.lines == 1 ? String(localized: "1 line") : String(localized: "\(pending.lines) lines")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(pending.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Status.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                Text(pending.detail).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled).padding(Space.s)
            }
            .frame(maxHeight: ChatAgentMetrics.detailHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
            HStack(spacing: Control.gap) {
                Button("Allow") { decide(true) }.buttonStyle(.neutralAction).keyboardShortcut(.defaultAction)
                Spacer(minLength: 0)
                Button("Deny") { decide(false) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .frame(height: Control.height).contentShape(Rectangle())
            }
        }
        .cardSurface()
        .accessibilityElement(children: .contain)
    }
}

enum ChatAgentMetrics {
    /// Command, diff and output boxes scroll past this height.
    static let detailHeight: CGFloat = 140
}
