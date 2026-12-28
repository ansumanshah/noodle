import NoodleModels
import SwiftUI

enum MenuBarPanel {
    static let width: CGFloat = 320
    static let answerHeight: CGFloat = 160
}

/// The menu bar panel: the local model first (state, Start or Stop, memory, a one-line Ask), then the engine's
/// containers, projects, ports and machines, then the app actions. Data is read when the panel becomes key.
struct MenuBarContent: View {
    let env: AppEnvironment
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let c = env.connection
        let menu = MenuBarStore.shared
        let summary = MenuBarSummary.make(containers: env.containers.items, machines: menu.machines, isUp: c.isUp, names: env.containers.names)
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(verbatim: String(localized: "Noodle · \(status(c))")).font(.callout.weight(.semibold)).padding(.horizontal, Space.s)
            MenuBarModelCard(env: env, menu: menu)
            heading(Route.Mode.containers.title)
            let count = env.containers.runningCount
            row(!c.isUp || c.transition != nil ? String(localized: "Not running")
                : count == 1 ? String(localized: "1 container running") : String(localized: "\(count) containers running")) {
                env.showMainWindow(.route(Route.Mode.containers.home))
            }
            if c.isUp, c.transition == nil, let vm = c.vmReadiness, vm.state == "running" {
                let stats = MenuBarSummary.vmStats(vm, cpuPercent: c.vmCPUPercent)
                if !stats.isEmpty { Text(verbatim: stats).font(.caption).foregroundStyle(.secondary).padding(.horizontal, Space.s) }
            }
            if !summary.items.isEmpty {
                heading(String(localized: "Projects"))
                ForEach(summary.items) { item in
                    row(item.title, dot: item.failed) { env.showMainWindow(item.destination) }
                    if let failure = item.failure { row(failure.text, dot: true) { env.showMainWindow(.container(failure.containerID)) } }
                }
                if summary.totalItems > summary.items.count { row(String(localized: "Show All \(summary.totalItems)")) { env.showMainWindow(.route(.containers)) } }
            }
            if !summary.ports.isEmpty {
                heading(String(localized: "Ports"))
                ForEach(summary.ports) { port in row(port.title) { activate(port) } }
                if summary.totalPorts > summary.ports.count { row(String(localized: "Show All \(summary.totalPorts)")) { env.showMainWindow(.route(.containers)) } }
            }
            if !summary.machines.isEmpty {
                heading(String(localized: "Machines"))
                ForEach(summary.machines) { machine in row(machine.title) { openShell(machine.name) } }
                if summary.totalMachines > summary.machines.count { row(String(localized: "Show All \(summary.totalMachines)")) { env.showMainWindow(.route(.machines)) } }
            }
            heading(Route.Mode.runners.title)
            let runners = env.runnerRepos
            row(!runners.on ? String(localized: "Off")
                : runners.jobs == 1 ? String(localized: "On · 1 job running") : String(localized: "On · \(runners.jobs) jobs running")) {
                env.showMainWindow(.route(Route.Mode.runners.home))
            }
            Divider().padding(.vertical, Space.xxs)
            row(String(localized: "Open Noodle"), enabled: env.nav.canChangeInstallation) { env.showMainWindow() }.keyboardShortcut("o")
            if c.isUp {
                row(String(localized: "Stop Noodle"), enabled: c.transition == nil) { Task { await env.stopDaemon() } }
            } else {
                row(String(localized: "Start Noodle Containers"), enabled: c.transition == nil && env.nav.canChangeInstallation) { Task { await env.startDaemon() } }
            }
            row(String(localized: "Star Noodle on GitHub"), enabled: StarAsk.repository != nil) { StarAsk.openRepository() }
            Divider().padding(.vertical, Space.xxs)
            row(String(localized: "Settings…")) { NSApp.activate(); openSettings() }.keyboardShortcut(",")
            row(String(localized: "Quit Noodle"), enabled: !env.nav.installationBusy) { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
        .padding(Space.s)
        .frame(width: MenuBarPanel.width)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, Space.s).padding(.top, Space.s)
    }

    private func row(_ title: String, dot: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.xs) {
                if dot { Circle().fill(Status.error).frame(width: Tile.dot, height: Tile.dot).accessibilityHidden(true) }
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(MenuBarRowStyle()).disabled(!enabled)
    }

    private func status(_ c: ConnectionModel) -> String {
        if let t = c.transition { return t == .starting ? String(localized: "Starting…") : String(localized: "Stopping…") }
        switch c.phase {
        case .up: return String(localized: "Running")
        case .connecting: return String(localized: "Checking…")
        case .down: return String(localized: "Stopped")
        }
    }

    /// Web ports open in the browser. Database ports copy their address, since a browser cannot show them.
    private func activate(_ port: MenuBarSummary.Port) {
        if port.copies {
            copyToPasteboard(port.address)
        } else if let url = port.endpoint.url {
            NSWorkspace.shared.open(url)
        }
    }

    private func openShell(_ name: String) {
        guard !env.demo else { return }
        do {
            try TerminalLauncher.open(machine: name)
        } catch { env.connection.message = error.localizedDescription }
    }
}

/// The model block: name and state, Start or Stop, memory in plain words, one Ask field and the streamed answer.
struct MenuBarModelCard: View {
    let env: AppEnvironment
    let menu: MenuBarStore
    @State private var question = ""

    var body: some View {
        let status = menu.modelStatus
        let running = status?.phase == .ready
        let starting = status?.phase == .starting || menu.starting
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: status?.model.flatMap { status?.phase == .stopped ? nil : (menu.modelName ?? $0) } ?? String(localized: "No model"))
                        .font(.callout.weight(.medium)).lineLimit(1)
                    Text(verbatim: MenuBarSummary.modelState(status?.phase, starting: menu.starting))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if running || starting {
                    Button("Stop", systemImage: "stop.fill") { Task { await menu.stop(env: env) } }
                        .buttonStyle(ControlButtonStyle(tint: Status.stopped)).disabled(menu.asking && !running)
                } else {
                    Button("Start", systemImage: "play.fill") { Task { await menu.start(env: env) } }
                        .buttonStyle(ControlButtonStyle(tint: Status.running)).disabled(menu.asking)
                }
            }
            if running, let bytes = menu.modelBytes {
                Text(verbatim: MenuBarSummary.memoryLine(modelBytes: bytes, totalBytes: ProcessInfo.processInfo.physicalMemory))
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField(text: $question, prompt: Text("Ask…")) { Text("Ask") }
                .textFieldStyle(.plain).padding(.horizontal, Space.m)
                .frame(height: Control.height).controlSurface()
                .disabled(menu.asking)
                .onSubmit { let text = question; question = ""; Task { await menu.ask(text, env: env) } }
            if let note = menu.note ?? menu.activeStore?.problem?.detail {
                Text(verbatim: note).font(.caption).foregroundStyle(Status.errorInk).fixedSize(horizontal: false, vertical: true)
            }
            if menu.asked, let store = menu.activeStore, !ModelReasoning(store.reply).answer.isEmpty {
                // A short answer sits as plain text; only one taller than the limit scrolls.
                let answer = Text(verbatim: ModelReasoning(store.reply).answer).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    answer
                    ScrollView { answer }
                }
                .frame(maxHeight: MenuBarPanel.answerHeight)
                if !menu.asking {
                    Button("Open in Chat") { menu.openInChat(env: env) }.buttonStyle(ControlButtonStyle(tint: .primary))
                }
            }
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// A panel row: full width, a hover fill like a menu item.
struct MenuBarRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        var body: some View {
            configuration.label
                .padding(.horizontal, Space.s).frame(height: RowSize.height)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Color.primary.opacity(hovered && enabled ? 0.08 : 0)))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(.rect)
                .onHover { hovered = $0 }
        }
    }
}
