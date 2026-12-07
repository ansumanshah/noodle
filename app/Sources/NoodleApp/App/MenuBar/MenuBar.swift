import NoodleCore
import SwiftUI
import NoodleModels

struct MenuBarLabel: View {
    let env: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let name = env.connection.isUp ? "MenuBarIcon" : "MenuBarIconOff"
        // The asset catalog exists only in the packaged app (make-app.sh); `swift run` falls back to a symbol.
        (NSImage(named: name) != nil ? Image(name) : Image(systemName: env.connection.isUp ? "shippingbox.fill" : "shippingbox"))
            .task { env.openMain = { openWindow(id: "main") } }
            .task { await MenuBarStore.shared.watchOpenings(env: env) }
    }
}


struct NoodleCommands: Commands {
    let env: AppEnvironment

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button("Set Up Noodle…") { env.nav.requestSetup() }
                .disabled(!env.nav.canChangeInstallation || env.nav.showUninstall)
            Button("Uninstall Noodle…", role: .destructive) { env.nav.showUninstall = true }
                .disabled(env.demo || env.macMachine.isActive || !env.nav.canChangeInstallation || env.nav.showSetup)
        }
        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(Route.Mode.allCases) { mode in
                Button(mode.title) { Motion.animate(Motion.standard) { env.nav.switchMode(mode) } }
                    .keyboardShortcut(mode.shortcutKey, modifiers: .command)
            }
            Divider()
            ForEach(env.nav.mode.routes) { r in
                Button(r.title) { env.nav.open(.route(r)) }
            }
            Divider()
            Button("Refresh") { Task { await env.sync.refreshWorkspace() } }.keyboardShortcut("r")
        }
        CommandGroup(after: .help) {
            Button("Star Noodle on GitHub") { StarAsk.openRepository() }.disabled(StarAsk.repository == nil)
        }
        CommandMenu("Container") {
            let ids = Array(env.nav.selectedContainers)
            let sel = ids.compactMap { env.containers.container($0) }
            Button("Start") { Task { await env.containers.perform(.start, ids: ids) } }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(sel.isEmpty || sel.allSatisfy(\.isRunning))
            Button("Stop") { Task { await env.containers.perform(.stop, ids: ids) } }
                .keyboardShortcut("x", modifiers: [.command, .shift]).disabled(!sel.contains(where: \.isRunning))
            Button("Restart") { Task { await env.containers.perform(.restart, ids: ids) } }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!sel.contains(where: \.isRunning))
            Divider()
            Button("Open in Terminal") { if let id = env.nav.focusedContainer { ContainerActions.openInTerminal(env: env, id: id) } }
                .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(env.nav.focusedContainer == nil)
            Button("Open in Browser") { if let id = env.nav.focusedContainer { ContainerActions.openInBrowser(env: env, id: id) } }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(env.nav.focusedContainer.flatMap { env.containers.container($0) }?.openablePorts.isEmpty ?? true)
            Divider()
            ForEach(Array(ContainerTab.allCases.enumerated()), id: \.element) { i, t in
                Button("Show \(t.title)") {
                    if let id = env.nav.focusedContainer { env.nav.open(container: id) }
                    env.nav.route = .containers
                    env.nav.tab = t
                }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option])
            }
            Divider()
            Button("Delete…") { ContainerActions.confirmRemove(env: env, ids: ids) }
                .keyboardShortcut(.delete, modifiers: .command).disabled(sel.isEmpty)
        }
    }
}
