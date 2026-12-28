import SwiftUI

/// What the agent's container comes with: the language tools and the memory.
struct ChatAgentSetupMenu: View {
    let store: ModelsPageStore

    private var agent: ChatAgentSession { store.agent }

    var body: some View {
        Menu {
            Picker("Tools", selection: Binding(get: { agent.setup.toolchain }, set: { value in
                Task { await agent.change { $0.toolchain = value } }
            })) {
                ForEach(ChatAgentToolchain.allCases) { Text(row($0)).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Memory", selection: Binding(get: { agent.setup.memoryGiB }, set: { store.setAgentMemory($0) })) {
                ForEach(ChatAgentSetup.sizes, id: \.self) { Text("\($0) GB").tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: Space.xs) {
                Text("\(agent.setup.toolchain.label) · \(agent.setup.memoryGiB) GB").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, Space.m).controlSurface()
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Container for Agent: \(agent.setup.toolchain.label), \(agent.setup.memoryGiB) GB of memory")
        .help("""
            The language tools and the memory in the agent's container. Pick your project's language so Agent can run its tests. \
            Changing it restarts the container; files stay, but installed packages outside the folder are gone.
            """)
        .task { if !store.demo { await agent.loadInstalled() } }
    }

    private func row(_ toolchain: ChatAgentToolchain) -> String {
        agent.installed.contains(toolchain) ? toolchain.label : String(localized: "\(toolchain.label) · \(toolchain.megabytes) MB download")
    }
}

/// What Agent is doing while no container is ready, with the way out.
struct ChatAgentStatus: View {
    let agent: ChatAgentSession
    let busy: Bool
    let chooseFolder: () -> Void

    var body: some View {
        switch agent.phase {
        case .starting:
            ProgressView().controlSize(.small).accessibilityHidden(true)
            if let toolchain = agent.downloading {
                Text("Downloading \(toolchain.label), about \(toolchain.megabytes) MB…").foregroundStyle(.secondary)
                Button("Cancel") { Task { await agent.cancelDownload() } }.buttonStyle(.neutralAction)
                    .help(agent.containerID == nil ? "Turn Agent off again" : "Keep the container you have")
            } else {
                Text(agent.workspace == nil ? "Copying the folder…" : "Starting the container…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.errorInk).lineLimit(3).help(message)
            // Without a copy the folder itself may be the problem, and trying it again would only repeat that.
            if agent.needsAnotherFolder {
                Button("Choose Folder…", action: chooseFolder).buttonStyle(.neutralAction)
                    .disabled(busy).help("Give Agent another folder")
            }
            Button("Try Again") { Task { await agent.retry() } }.buttonStyle(.neutralAction)
        case .ready, .off: EmptyView()
        }
    }

    /// Said to VoiceOver when the state changes, because nothing moves the focus there.
    static func announcement(_ agent: ChatAgentSession) -> String? {
        if let toolchain = agent.downloading { return String(localized: "Downloading \(toolchain.label)") }
        switch agent.phase {
        case .ready: return String(localized: "Agent is ready with \(agent.setup.toolchain.label)")
        case .failed(let message): return message
        case .starting, .off: return nil
        }
    }
}
