import SwiftUI

/// One server: whether chats get it, what it may reach, its tools and what it printed.
struct ToolServerDetail: View {
    let store: ToolServersStore
    let server: ToolServer
    let edit: () -> Void
    let remove: () -> Void
    @State private var copied = false

    private var phase: ToolServersStore.Phase { store.phase(server.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.page) {
                header
                if case .failed(let reason) = phase {
                    ErrorCard(title: String(localized: "\(server.name) did not start"), detail: reason,
                              action: (String(localized: "Try Again"), false, { Task { await store.start(server.id) } }),
                              dismiss: { Task { await store.stop(server.id) } })
                }
                reach
                tools
                if let lines = store.logs[server.id], !lines.isEmpty { log(lines) }
            }
            .padding(Space.page)
        }
        .motion(Motion.standard, value: phase)
        .autoReset($copied, to: false)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s) { nameAndStatus; Spacer(minLength: Space.s); chatSwitch }
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(spacing: Space.s) { nameAndStatus }
                    HStack(spacing: Space.s) { chatSwitch }
                }
            }
            Text(server.source == .image ? "\(server.image) \(server.commandLine)" : server.commandLine)
                .font(.caption.monospaced()).unhyphenated().foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
            // One row, or two when the window is too narrow for four buttons.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Control.gap) { runButtons; copyButton(.neutralAction); Spacer(minLength: 0); removeButton }
                VStack(alignment: .leading, spacing: Control.gap) {
                    // With the sidebar at its widest a long label has no room: stack the first two, and
                    // leave Copy its symbol.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Control.gap) { runButtons }
                        VStack(alignment: .leading, spacing: Control.gap) { runButtons }
                    }
                    ViewThatFits(in: .horizontal) {
                        copyButton(.neutralAction)
                        copyButton(.iconAction)
                    }
                    removeButton
                }
            }
            .disabled(store.demo)
        }
    }

    @ViewBuilder private var nameAndStatus: some View {
        Text(server.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
        if phase.isBusy { ProgressView().controlSize(.small) }
        Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1).contentTransition(.opacity)
    }

    @ViewBuilder private var chatSwitch: some View {
        Text("Use in chats").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
        Toggle("Use in chats", isOn: Binding(get: { server.on }, set: { value in store.change(server.id) { $0.on = value } }))
            .toggleStyle(.tintedSwitch).disabled(store.demo)
    }

    @ViewBuilder private var runButtons: some View {
        if phase == .running || phase.isBusy {
            Button("Stop", systemImage: "stop.fill") { Task { await store.stop(server.id) } }
                .buttonStyle(.neutralAction).foregroundStyle(Status.stoppedInk)
        } else {
            Button("Start", systemImage: "play.fill") { Task { await store.start(server.id) } }
                .buttonStyle(.neutralAction).foregroundStyle(Status.runningInk)
        }
        Button("Edit…", action: edit).buttonStyle(.neutralAction)
    }

    private func copyButton(_ style: ControlButtonStyle) -> some View {
        Button(copied ? "Copied" : "Copy for Other Apps", systemImage: copied ? "checkmark" : "doc.on.doc") {
            copyToPasteboard(ToolServerExport.json(server))
            copied = true
        }
        .buttonStyle(style).contentTransition(.symbolEffect(.replace))
        .help("Copies an mcpServers setup for Claude Code, Cursor and others. It runs the same container; fill in the values yourself. There it can use the internet, except an image set to Network Off.")
    }

    private var removeButton: some View { Button("Remove…", action: remove).buttonStyle(.neutralAction) }

    private var progress: String { if case .downloading(let step) = phase { step } else { store.status(server) } }

    private var reach: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("What it can reach").font(.headline)
            Label(network, systemImage: server.network == .off ? "network.slash" : "globe").font(.callout)
                .foregroundStyle(server.network == .internet ? Status.warningInk : .primary)
            ForEach(server.mounts, id: \.self) { mount in
                Label("\(mount.source) · \(mount.writable ? String(localized: "can change files") : String(localized: "read only"))",
                      systemImage: mount.isFolder ? "folder" : "externaldrive")
                    .font(.callout).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(mount.isFolder && mount.writable ? Status.warningInk : .primary)
            }
            if !server.mounts.contains(where: \.isFolder) {
                Label("None of your folders", systemImage: "folder").font(.callout).foregroundStyle(.secondary)
            }
            if !server.variables.isEmpty {
                Label("Values from the Keychain: \(server.variables.joined(separator: ", "))", systemImage: "key").font(.callout)
            }
        }
        .labelStyle(EvenIconLabelStyle())
        .cardSurface(tinted: false)
    }

    private var network: String {
        switch server.network {
        case .off: String(localized: "No network")
        case .sites(let sites): String(localized: "Only \(sites.joined(separator: ", "))")
        case .internet: String(localized: "The internet, but not this Mac or your local network")
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text("Tools").font(.headline)
                Spacer(minLength: Space.s)
                if server.estimatedTokens > 0 {
                    Text("About \(server.estimatedTokens.formatted()) tokens in every message").font(.caption)
                        .foregroundStyle(server.estimatedTokens > 4_000 ? Status.warningInk : .secondary)
                        .help("The model reads the description of every tool that is on. Turn off the ones you don’t need.")
                }
            }
            if server.tools.isEmpty {
                Text("The list appears after the first start.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(server.tools) { tool in
                HStack(spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(tool.shownName).font(.callout.monospaced()).unhyphenated()
                        Text(ChatAgentPolicy.visible(tool.description)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .help(tool.description)
                    }
                    Spacer(minLength: 0)
                    Toggle(tool.shownName, isOn: Binding(get: { !server.hidden.contains(tool.name) }, set: { value in
                        store.change(server.id) { if value { $0.hidden.remove(tool.name) } else { $0.hidden.insert(tool.name) } }
                    }))
                    .toggleStyle(.tintedSwitch).disabled(store.demo || !server.on)
                }
            }
        }
        .cardSurface(tinted: false)
    }

    private func log(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text("Log").font(.headline)
                Spacer(minLength: 0)
                Button("Copy Log", systemImage: "doc.on.doc") { copyToPasteboard(lines.joined(separator: "\n")) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).hoverFill()
            }
            MonospacedBox(text: Text(lines.joined(separator: "\n")), maxHeight: ToolServerMetrics.logHeight, fromEnd: true)
        }
        .cardSurface(tinted: false)
    }
}

/// The setup other MCP apps read. Values stay out: only their names are written.
enum ToolServerExport {
    static func arguments(_ server: ToolServer) -> [String] {
        var words = ["run", "-i", "--rm", "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--memory", "1g"]
        if server.network == .off, server.source == .image { words += ["--network", "none"] }
        for name in server.variables { words += ["-e", name] }
        for mount in server.mounts { words += ["-v", "\(mount.source):\(mount.target)" + (mount.writable ? "" : ":ro")] }
        if server.source != .image { words += ["-v", "\(server.volume)-shared:/root"] }
        if let entrypoint = server.entrypoint { words += ["--entrypoint", entrypoint] }
        return words + [server.image] + ToolServerCommand.start(server)
    }

    static func json(_ server: ToolServer) -> String {
        var entry: [String: Any] = ["command": "docker", "args": arguments(server)]
        if !server.variables.isEmpty { entry["env"] = Dictionary(uniqueKeysWithValues: server.variables.map { ($0, "") }) }
        let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": [server.name: entry]],
                                               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Symbols differ in width; one column for them keeps the words below each other.
private struct EvenIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.s) {
            configuration.icon.frame(width: Space.l)
            configuration.title
        }
    }
}
