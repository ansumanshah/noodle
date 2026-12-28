import SwiftUI

/// Above the composer: the Agent switch, and while it is on the folder, internet, approval level, Stop,
/// a waiting step and the review of changes.
struct ChatAgentBar: View {
    let store: ModelsPageStore
    @State private var showsHistory = false
    @State private var discarding: ChatAgentDiscard?

    private var agent: ChatAgentSession { store.agent }
    private var on: Bool { store.agentOn }
    private var running: Bool { on && store.activity == .prompt }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let pending = agent.pending, on { ChatAgentApprovalCard(pending: pending, decide: agent.decide) }
            if on, !running, !agent.changes.isEmpty || agent.report != nil { ChatAgentReview(store: store) }
            if let notice = agent.notice, on {
                Label(notice, systemImage: "gauge.with.dots.needle.100percent")
                    .font(.caption).foregroundStyle(Status.warningInk).fixedSize(horizontal: false, vertical: true)
            }
            controls
        }
        .padding(.horizontal, Space.xs)
        .motion(Motion.standard, value: agent.pending?.id)
        .motion(Motion.standard, value: agent.changes)
        .motion(Motion.standard, value: agent.report)
        .motion(Motion.snappy, value: agent.applied.isEmpty)
        .motion(Motion.snappy, value: on)
        .motion(Motion.standard, value: agent.phase)
        .motion(Motion.standard, value: agent.downloading)
        .onChange(of: on ? ChatAgentStatus.announcement(agent) : nil) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: agent.notice) { _, text in if let text, on { AccessibilityNotification.Announcement(text).post() } }
        .alert("Discard Agent’s changes?", isPresented: $discarding.isPresent(), presenting: discarding) { which in
            Button(which == .here ? "Turn Off and Discard" : "Discard and Start Here", role: .destructive) { store.setAgent(which == .elsewhere) }
            Button("Cancel", role: .cancel) {}
        } message: { which in
            Text(which == .here
                 ? "What Agent changed in its copy of \(agent.folder?.lastPathComponent ?? "") is not applied yet, and is lost when Agent is off. Your own folder is not touched."
                 : "Agent is on in another chat, with changes to its copy of \(agent.folder?.lastPathComponent ?? "") that are not applied yet. They are lost when you start here. Your own folder is not touched.")
        }
        .task { if !store.demo { await agent.loadApplied() } }
    }

    /// One row, or two when the window is narrow.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Control.gap) { agentSwitch; if on { details }; history; Spacer(minLength: 0); stop }
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Control.gap) { agentSwitch; if on { place }; Spacer(minLength: 0); history; stop }
                if on { HStack(spacing: Control.gap) { access; Spacer(minLength: 0) } }
            }
        }
        .font(.caption)
    }

    @ViewBuilder private var agentSwitch: some View {
        Toggle(isOn: Binding(get: { on }, set: setAgent)) { Label("Agent", systemImage: "shippingbox") }
            .toggleStyle(.tintedSwitch)
            .disabled(store.demo || running || agent.changingFolder)
            .help("Let the model run commands and edit files in a Linux container, on a copy of a folder")
        // The switch style draws no label of its own.
        Label("Agent", systemImage: "shippingbox").foregroundStyle(.secondary).accessibilityHidden(true)
    }

    /// Off, or on in this chat while another has Agent, throws unapplied changes away. That asks first.
    private func setAgent(_ on: Bool) {
        if store.agentHasUnappliedWork { discarding = on ? .elsewhere : .here } else { store.setAgent(on) }
    }

    @ViewBuilder private var history: some View {
        if !agent.applied.isEmpty {
            Button("Applied changes", systemImage: "clock.arrow.circlepath") { showsHistory.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).hoverFill()
                .disabled(running)
                .help("See what Agent changed in your folders, and undo it")
                .popover(isPresented: $showsHistory, arrowEdge: .top) { ChatAgentHistory(agent: agent) }
                .transition(.opacity)
        }
    }

    @ViewBuilder private var stop: some View {
        if running {
            Button("Stop", systemImage: "stop.fill") { store.stopAgentRun() }
                .buttonStyle(.neutralAction).foregroundStyle(Status.stoppedInk)
                .help("End the reply and every command running in the container")
        }
    }

    @ViewBuilder private var details: some View { place; access }

    @ViewBuilder private var place: some View {
        Label(agent.folder?.lastPathComponent ?? "", systemImage: "folder")
            .lineLimit(1).truncationMode(.middle)
            .help("A copy of \(agent.folder?.path ?? ""), at /work in the container")
        ChatAgentSetupMenu(store: store).disabled(running || agent.phase == .starting)
    }

    @ViewBuilder private var access: some View {
        if agent.phase == .ready {
            Toggle(isOn: Binding(get: { agent.setup.internet }, set: { value in Task { await agent.change { $0.internet = value } } })) {
                Text("Internet")
            }
            .toggleStyle(.tintedSwitch)
            .disabled(running)
            .help("""
                Off: the container has no network. On: it can reach the internet, and also services on this Mac and your \
                local network, including the model server. Turning it on or off restarts the container; files stay.
                """)
            Label("Internet", systemImage: "globe").foregroundStyle(agent.setup.internet ? Status.warningInk : .secondary).accessibilityHidden(true)
            if let left = agent.workspace?.secretsLeftOut, !left.isEmpty, !agent.includesSecrets {
                Button(left.count == 1 ? String(localized: "1 secret file left out") : String(localized: "\(left.count) secret files left out"),
                       systemImage: "key") { Task { await agent.includeSecrets() } }
                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(running)
                    .help("Left out of the copy: \(left.prefix(8).joined(separator: ", ")). Click to make a fresh copy that includes them.")
            }
            MenuPicker(title: String(localized: "Approval"), value: agent.level.label,
                       selection: Binding(get: { agent.level }, set: { agent.level = $0 })) {
                ForEach(ChatAgentApproval.allCases) { Text($0.label).tag($0) }
            }
        } else {
            ChatAgentStatus(agent: agent, busy: running || agent.changingFolder) { store.setAgent(true) }
        }
    }
}

/// Which unapplied work turning the switch would throw away.
enum ChatAgentDiscard: Identifiable {
    case here, elsewhere
    var id: Self { self }
}
