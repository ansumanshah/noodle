import SwiftUI

/// Tools: MCP servers in containers. The list on the left, the selected one on the right.
struct ToolServersPage: View {
    @Bindable var store: ToolServersStore
    @State private var selected: UUID?
    @State private var adding = false
    @State private var editing: ToolServer?
    @State private var removing: ToolServer?

    init(store: ToolServersStore, selected: UUID? = nil) {
        self.store = store
        _selected = State(initialValue: selected)
    }

    /// The list's last row, for the remembered answers.
    static let approvals = UUID()

    private var showsApprovals: Bool { selected == Self.approvals }
    private var current: ToolServer? { showsApprovals ? nil : store.server(selected) ?? store.servers.first }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = store.problem { ErrorBanner(message: problem) { store.problem = nil } }
            if let problem = store.rules.problem { ErrorBanner(message: problem) { store.rules.problem = nil } }
            ListDetail(ids: store.servers.map(\.id) + [Self.approvals], selection: $selected) { list } detail: {
                if showsApprovals {
                    ToolRulesView(rules: store.rules, server: { store.server($0)?.name }, disabled: store.demo).transition(.opacity)
                } else if let current {
                    ToolServerDetail(store: store, server: current, edit: { editing = current }, remove: { removing = current })
                        .id(current.id).transition(.opacity)
                } else {
                    EmptyState(symbol: Route.tools.symbol, title: String(localized: "No tools yet"),
                               message: String(localized: "Give your models tools such as GitHub, a database or a browser. Paste the setup from any MCP server’s README. Each one runs in its own container, without your files or the internet unless you allow them."),
                               action: (String(localized: "Add Tools…"), store.demo, { adding = true }))
                        .transition(.opacity)
                }
            }
        }
        .motion(Motion.standard, value: showsApprovals ? Self.approvals : current?.id)
        .pageSummary(store.servers.isEmpty ? nil : summary)
        .pageActions([PageAction(id: "add-tools", title: "Add Tools", symbol: "plus", disabled: store.demo) { adding = true }])
        .sheet(isPresented: $adding) { ToolServerSheet(store: store) { selected = $0 } }
        .sheet(item: $editing) { ToolServerSheet(store: store, editing: $0) { selected = $0 } }
        .alert("Remove \(removing?.name ?? "")?", isPresented: $removing.isPresent(), presenting: removing) { server in
            Button("Remove", role: .destructive) { Task { await store.remove(server.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This deletes its container, its downloaded packages and the values you saved for it. Your folders are not touched.")
        }
    }

    private var summary: String {
        let count = store.servers.reduce(0) { $0 + $1.offered.count }
        return count == 1 ? String(localized: "1 tool for your chats") : String(localized: "\(count) tools for your chats")
    }

    @ViewBuilder private var list: some View {
        ForEach(store.servers) { server in
            HStack(spacing: Space.s) {
                StatusDot(color: color(server))
                RowText(title: server.name, detail: store.status(server), cut: .middle)
                Spacer(minLength: 0)
            }
            .selectableRow(selected: server.id == current?.id) { selected = server.id }
        }
        if !store.servers.isEmpty { Divider().padding(.vertical, Space.xxs) }
        HStack(spacing: Space.s) {
            Image(systemName: "hand.raised").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Approvals")
            Spacer(minLength: 0)
            if !store.rules.rules.isEmpty { Text(store.rules.rules.count.formatted()).font(.callout).monospacedDigit().foregroundStyle(.secondary) }
        }
        .selectableRow(selected: showsApprovals) { selected = Self.approvals }
    }

    private func color(_ server: ToolServer) -> Color {
        switch store.phase(server.id) {
        case .running: Status.running
        case .failed: Status.error
        case .starting, .downloading: Status.warning
        case .stopped: Status.idle
        }
    }
}

enum ToolServerMetrics {
    static let sheetWidth: CGFloat = 520
    static let pasteHeight: CGFloat = 160
    static let logHeight: CGFloat = 180
}

extension ToolServersStore {
    func status(_ server: ToolServer) -> String {
        switch phase(server.id) {
        case .running: String(localized: "Running")
        case .starting: String(localized: "Starting…")
        case .downloading: String(localized: "Downloading…")
        case .failed: String(localized: "Did not start")
        case .stopped where !server.on: String(localized: "Off")
        case .stopped where server.tools.isEmpty: String(localized: "Not started yet")
        case .stopped: String(localized: "Starts when needed")
        }
    }
}
