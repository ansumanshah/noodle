import SwiftUI
import SystemConfiguration

/// The one header for every mode, drawn in the page (not NSToolbar, whose items do not follow a window that shrinks).
/// Leading: host chip, mode switcher (and the sidebar toggle and section tabs once the sidebar hides). Trailing, in this
/// order: page search, page actions, the Models picker, Terminal. Every item is `Control.height` tall on the control
/// surface, `Space.s` apart, `Space.toolbarInset` from the edge.
struct WindowToolbar: View {
    let env: AppEnvironment
    let terminal: TerminalWorkspace
    let sidebarHidden: Bool
    let pageActions: [PageAction]
    /// The detail column's width, measured on the page below: the header cannot measure itself, since it grows past its column.
    let width: CGFloat
    let toggleSidebar: () -> Void

    /// The header's own height, which pages start below.
    static let height: CGFloat = 52
    /// The close, minimise and zoom buttons, which the header clears once the sidebar no longer sits under them.
    private static let windowButtons: CGFloat = 90
    /// The narrowest column with room for this Mac's name beside every mode's name and a full search field.
    private static let hostFrom: CGFloat = 1000
    /// Room kept for the trailing controls whatever page is open, so the header does not change with the pages opened before.
    /// Search, two page actions and Terminal; a page with more takes what it needs.
    private var trailingReserve: CGFloat {
        let search = width < ToolbarTrailing.foldBelow ? Control.height : ToolbarTrailing.searchWidth
        return search + 3 * (Control.height + Space.s)
    }
    /// Search state lives here, not in the row: `ViewThatFits` keeps one copy of each row, so state inside a row is
    /// lost whenever the header changes rows, and opening the search is itself what widens the header.
    @FocusState private var searchFocused: Bool
    @State private var searchOpen = false

    var body: some View {
        // The fullest header that fits: this Mac and all names, all names, then only the selected mode and page named, then icons only.
        // Measured, not a width threshold: what fits depends on the page's actions and on whether the sidebar is hidden.
        ViewThatFits(in: .horizontal) {
            // By width alone, so this Mac's name does not come and go between pages and modes.
            if width >= Self.hostFrom { row(compact: false, host: true) }
            row(compact: false)
            row(compact: true)
            // Keep the buttons at both ends while the search field gives up space.
            row(compact: true, tight: true).frame(width: width, alignment: .leading)
        }
        .frame(width: width, height: Self.height, alignment: .leading)
    }

    private func row(compact: Bool, host: Bool = false, tight: Bool = false) -> some View {
        HStack(spacing: Space.m) {
            // With the sidebar shown its toggle sits at the right end of the sidebar; hidden, it comes here.
            if sidebarHidden { SidebarToggle(hidden: true, action: toggleSidebar) }
            if host {
                HostChip(env: env)
                    .fixedSize()
                    .help(env.sidebarStatusText)
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(env.sidebarStatusText)
                    .accessibilityIdentifier("toolbar-host")
            }
            ModeSwitcher(nav: env.nav, compact: compact, iconsOnly: tight).fixedSize()
            // The sidebar lists the sections when it shows; a mode with one page has nothing to switch.
            if sidebarHidden, env.nav.mode.routes.count > 1 { SectionPill(env: env, iconsOnly: tight).fixedSize() }
            Spacer(minLength: Space.m)
            ToolbarTrailing(env: env, terminal: terminal, pageActions: pageActions, windowWidth: width, compact: compact, tight: tight,
                            searchFocused: $searchFocused, searchOpen: $searchOpen)
                .frame(minWidth: tight ? nil : trailingReserve, alignment: .trailing)
        }
        .padding(.leading, sidebarHidden ? Self.windowButtons : Space.toolbarInset)
        .padding(.trailing, Space.toolbarInset)
        .frame(minWidth: width, alignment: .leading)
    }
}

/// The sidebar toggle in the app's control style. One copy shows at a time: in the sidebar, or in the toolbar once it hides.
struct SidebarToggle: View {
    let hidden: Bool
    let action: () -> Void

    var body: some View {
        Button(hidden ? "Show Sidebar" : "Hide Sidebar", systemImage: "sidebar.left", action: action)
            .labelStyle(.iconOnly).buttonStyle(.iconAction)
            .keyboardShortcut("s", modifiers: [.control, .command])
            .help(hidden ? "Show Sidebar (⌃⌘S)" : "Hide Sidebar (⌃⌘S)")
            .accessibilityLabel(hidden ? "Show Sidebar" : "Hide Sidebar")
            .accessibilityIdentifier("toolbar-sidebar-toggle")
    }
}

/// Search, page actions, the Models picker and Terminal as one toolbar item, `Space.toolbarInset` from the trailing edge.
private struct ToolbarTrailing: View {
    let env: AppEnvironment
    let terminal: TerminalWorkspace
    let pageActions: [PageAction]
    let windowWidth: CGFloat
    let compact: Bool
    /// The narrowest row drops the model picker; the composer still names the model.
    let tight: Bool
    var searchFocused: FocusState<Bool>.Binding
    /// The folded search was opened; it folds again once it loses focus while empty.
    @Binding var searchOpen: Bool
    static let searchWidth: CGFloat = 220
    /// Below this column width the header has no room for the full field.
    static let foldBelow: CGFloat = 900

    private var searchFolded: Bool { windowWidth < Self.foldBelow && env.nav.search.isEmpty && !searchOpen }

    var body: some View {
        HStack(spacing: Space.s) {
            if env.nav.hasSearch {
                ToolbarSearch(nav: env.nav, focused: searchFocused, open: $searchOpen, folded: searchFolded)
                    .frame(minWidth: searchFolded || tight ? Control.height : Self.searchWidth,
                           maxWidth: searchFolded ? Control.height : Self.searchWidth)
            }
            controls.fixedSize()
        }
        .motion(Motion.snappy, value: searchFolded)
        .onChange(of: env.nav.route) { searchOpen = false }
    }

    private var controls: some View {
        HStack(spacing: Space.s) {
            ForEach(pageActions) { action in
                Button(action.title, systemImage: action.symbol) { action.run() }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(ControlButtonStyle(tint: .primary, square: action.iconOnly))
                    .disabled(action.disabled)
                    .help(action.help ?? action.title)
                    .accessibilityLabel(action.title)
                    .accessibilityIdentifier("toolbar-\(action.id)")
            }
            if env.nav.route == .containers, !env.nav.selectedContainers.isEmpty {
                ContainerToolbarButtons(env: env)
            }
            if env.nav.route == .chat {
                let store = ModelsPage.sharedStore(demo: env.demo)
                ModelChatToolbarControls(store: store, compact: compact)
                if !tight {
                    ModelWorkspaceHeader(store: store, selected: store.selectedModel, select: { store.selectedModelID = $0 },
                                         compact: compact)
                        .toolbarPicker
                    if store.status.phase == .ready { ModelUsageButton(store: store, env: env) }
                }
            }
            Button("Terminal", systemImage: "terminal") { terminal.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(ControlButtonStyle(tint: terminal.isOpen ? WorkspaceStyle.accent : .primary, square: true))
                .help("Toggle terminal (⌃`)")
                .accessibilityLabel("Terminal")
                .accessibilityIdentifier("toolbar-terminal")
        }
    }
}

/// The page search field. Command-F focuses it, Escape clears it. Folded, it is a 32 pt magnifier that opens the field.
private struct ToolbarSearch: View {
    let nav: NavigationModel
    var focused: FocusState<Bool>.Binding
    @Binding var open: Bool
    let folded: Bool

    var body: some View {
        @Bindable var nav = nav
        let prompt = nav.mode == .databases ? String(localized: "Search tables") : String(localized: "Search \(nav.route.title.lowercased())")
        Group {
            if folded {
                Button(prompt, systemImage: "magnifyingglass") { open = true; focused.wrappedValue = true }
                    .labelStyle(.iconOnly).buttonStyle(.iconAction)
                    .help(prompt)
                    .accessibilityLabel(prompt)
            } else {
                SearchField(prompt: prompt, text: $nav.search, focus: focused)
                    // The field replaces the magnifier in the same click, so focus is asked for once it exists.
                    .onAppear { if open { focused.wrappedValue = true } }
                    .onExitCommand { nav.search = ""; focused.wrappedValue = false; open = false }
                    .onChange(of: focused.wrappedValue) { _, now in if !now { open = false } }
            }
        }
        .background { Button("Find") { open = true; focused.wrappedValue = true }.keyboardShortcut("f").hidden() }
        .accessibilityIdentifier("toolbar-search")
    }
}

extension NavigationModel {
    /// The Overview and Models filter nothing, and macOS machines have no list, so they show no search field.
    var hasSearch: Bool {
        !(route == .overview || route == .runners || route.isModels || (route == .machines && machinePlatform == .macOS))
    }
}

/// Noodle plus this Mac's name, the way a terminal shows the host it is attached to.
struct HostChip: View {
    let env: AppEnvironment
    // Read from the local configuration store; Host.current() can wait on DNS.
    private static let macName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? String(localized: "This Mac")

    var body: some View {
        HStack(spacing: Space.s) {
            Group {
                Text("Noodle").fontWeight(.semibold)
                Text("Beta").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                    .background(.quaternary, in: Capsule())
                Text(env.demo ? "Mac" : Self.macName).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, Space.m)
        .frame(height: Control.height)
        .controlSurface()
        .contentShape(.rect(cornerRadius: Control.radius))
    }
}

extension AppEnvironment {
    /// Same text the sidebar card shows, for the toolbar dot's help and accessibility value.
    var sidebarStatusText: String { runtimeSummary.text }
}
