import SwiftUI

struct RootView: View {
    let env: AppEnvironment
    @State private var visibility: NavigationSplitViewVisibility = DemoFlags.sidebarHidden ? .detailOnly : .all
    /// What AppKit really shows. It can differ from `visibility` after AppKit expands or collapses the column itself.
    @State private var sidebarCollapsed = DemoFlags.sidebarHidden
    @State private var terminal: TerminalWorkspace
    @State private var detailWidth: CGFloat = 1000
    @State private var sidebar = SidebarHandle()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(env: AppEnvironment) {
        self.env = env
        _terminal = State(initialValue: TerminalWorkspace(socketPath: env.paths.socket.path,
                                                         docker: TerminalLaunch.docker(paths: env.paths), demo: env.demo,
                                                         home: env.paths.root))
    }

    var body: some View {
        @Bindable var nav = env.nav
        let showsInspector = nav.route == .containers && nav.detailContainer.flatMap { env.containers.container($0) } != nil
        VStack(spacing: 0) {
        NavigationSplitView(columnVisibility: $visibility) {
            SidebarView(env: env) { setSidebar(collapsed: true) }
                // The app's own toggle sits at the top of the sidebar, beside the window buttons.
                .toolbar(removing: .sidebarToggle)

                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 240)
        } detail: {
            detailColumn
            .navigationTitle(env.nav.selectedProject ?? (nav.route == .containers ? String(localized: "Workspace") : nav.route.title))
            .navigationSubtitle(subtitle)
            .background(WorkspaceStyle.content)
        }
        .motion(Motion.snappy, value: visibility)
        // Under both columns, like an editor's status bar, so it shows in every mode and with the sidebar hidden.
        // Stacked, not a safe-area inset: the inset does not reach the AppKit-hosted columns, so pages drew under it.
        StatusFooter(env: env)
        }
        // Each page draws its own heading, so the toolbar repeats neither the title nor a second background.
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background(SidebarCollapseReader(initial: DemoFlags.sidebarHidden ? true : nil, handle: sidebar) { collapsed in
            sidebarCollapsed = collapsed
            // Keep the binding in step, so the next toggle starts from what is on screen.
            let shown: NavigationSplitViewVisibility = collapsed ? .detailOnly : .all
            if (visibility == .detailOnly) != collapsed { visibility = shown }
        }.frame(width: 0, height: 0))
        .background(TerminalWindowBinding(workspace: terminal).frame(width: 0, height: 0))
        .background(WorkspaceWindow(showsInspector: showsInspector))
        .onChange(of: nav.search) { _, term in
            if nav.mode == .databases, sidebarCollapsed, !term.isEmpty { setSidebar(collapsed: false) }
        }
        .background(CompactScrollbars().id(nav.route).frame(width: 0, height: 0))
        .scrollIndicators(.never)
        .focusedSceneValue(\.terminalWorkspace, terminal)
        .sheet(isPresented: $nav.showSetup) { SetupSheet(env: env).compactScrollbars() }
        .sheet(isPresented: $nav.showWelcome) { WelcomeSheet(env: env).compactScrollbars() }
        .sheet(isPresented: $nav.showDockerDefault) { DockerDefaultSheet(env: env) }
        .sheet(isPresented: $nav.showUninstall) { UninstallNoodleSheet(env: env) }
        .confirmationDialog(
            nav.confirmation?.title ?? "", isPresented: $nav.confirmation.isPresent(),
            titleVisibility: .visible, presenting: nav.confirmation
        ) { c in
            Button(c.confirmLabel, role: .destructive) { Task { await c.action() } }
            Button("Cancel", role: .cancel) {}
        } message: { c in Text(c.message) }
        .overlay(alignment: .top) {
            if let message = env.connection.message, !nav.route.isModels {
                ErrorBanner(message: message) { env.connection.message = nil }
                    .padding(.top, WindowToolbar.height)
            }
        }
        // Models keeps it at the top: the chat composer, where the ask follows a reply, fills the bottom.
        .overlay(alignment: nav.route.isModels ? .topTrailing : .bottomTrailing) {
            if env.starAsk.isShowing {
                StarAskCard(ask: env.starAsk)
                    .padding(.trailing, Space.panel)
                    .padding(nav.route.isModels ? .top : .bottom,
                             nav.route.isModels ? WindowToolbar.height + Space.s : Control.chipHeight + Space.panel)
                    .transition(.opacity)
            }
        }
        .motion(Motion.snappy, value: env.starAsk.isShowing)
        // Sidebar, toolbar and terminal sit outside DetailRouter, so the mode tone is set here too.
        .environment(\.productTone, nav.route.tone)
        .tint(WorkspaceStyle.accent)
        .accentColor(WorkspaceStyle.accent)
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .frame(minWidth: WorkspaceStyle.minWindowSize.width, minHeight: WorkspaceStyle.minWindowSize.height)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            env.sync.setWindowVisible(true)
            if env.demo, CommandLine.arguments.contains("--demo-terminal"), !terminal.isOpen { terminal.open() }
            if let id = env.demoSelect, let c = env.containers.items.first(where: { $0.name == id || $0.id == id }) { env.nav.open(container: c.id) }
        }
        .onChange(of: env.containers.loaded) { _, loaded in
            if loaded, let id = env.demoSelect, let c = env.containers.items.first(where: { $0.name == id || $0.id == id }) { env.nav.open(container: c.id) }
        }
        .onChange(of: nav.route) { _, _ in nav.search = "" }
        .onReceive(NotificationCenter.default.publisher(for: StarAsk.chatReplied)) { _ in env.starAsk.show() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            DataConnections.checkOpenDatabases()
            Task { await env.sync.refreshDockerTarget() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            DataConnections.checkOpenDatabases()
        }
        .onChange(of: env.connection.phase) { _, phase in
            // First launch: the welcome, once, in place of the Docker assistant. It covers Models too, so any page qualifies.
            if case .down = phase, !WelcomeFlow.offeredThisLaunch, !env.containers.loaded, !nav.showsMacMachine, !nav.showSetup, !nav.showUninstall,
               WelcomeFlow.shouldShow(scripted: env.demo || WelcomeSheet.scripted, needsSetup: env.connection.needsSetup,
                                      canChangeInstallation: nav.canChangeInstallation) {
                WelcomeFlow.offeredThisLaunch = true
                nav.showWelcome = true
            }
        }
    }

    /// The page under the header, with the terminal panel below it.
    private var detailColumn: some View {
        VSplitView {
                DetailRouter(env: env, sidebarHidden: sidebarCollapsed)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
                    .padding(.top, WindowToolbar.height)
                    // The active page owns these closures, even when the next page has identical buttons.
                    .overlayPreferenceValue(PageActionsKey.self) { pageActions in
                        WindowToolbar(env: env, terminal: terminal, sidebarHidden: sidebarCollapsed, pageActions: pageActions,
                                      width: detailWidth) {
                            setSidebar(collapsed: !sidebarCollapsed)
                        }
                        // AppKit draws a split page's divider up to the window's top edge, through the mode names.
                        .background(WorkspaceStyle.content)
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .frame(minHeight: 120)
                if terminal.isOpen {
                    TerminalPanel(workspace: terminal)
                        .frame(minHeight: 160, idealHeight: 240)
                        .transition(reduceMotion ? .identity : .slide(from: .bottom))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.88), value: terminal.isOpen)
    }

    /// Drives AppKit's sidebar item, which the reader reports back; the binding only when the item is not found yet.
    private func setSidebar(collapsed: Bool) {
        if !sidebar.setCollapsed(collapsed, animated: !reduceMotion) { visibility = collapsed ? .detailOnly : .all }
    }

    private var subtitle: String {
        if env.nav.showsMacMachine { return env.macMachine.statusText }
        switch env.connection.phase {
        case .up: return ""
        case .connecting: return String(localized: "Connecting…")
        case .down: return String(localized: "Not running")
        }
    }
}
