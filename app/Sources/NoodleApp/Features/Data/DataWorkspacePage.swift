import NoodleData
import SwiftUI

enum DataPane {
    static let sideWidth: CGFloat = 300
    static let editorHeight: CGFloat = 170
    static let tabWidth: CGFloat = 180
    /// A narrow detail column shows the inspector below the tabs, in place of the grid.
    static let besideFrom: CGFloat = 720
}

/// Tables and queries in tabs, with the chosen row or a chat beside them.
struct DataWorkspacePage: View {
    @Bindable var store: DataStore
    @State private var width: CGFloat = 0
    @State private var showsDetails = false
    private var workspace: DataWorkspace { store.workspace }
    private var compact: Bool { width < DataPane.besideFrom }
    /// Without room beside the table the side takes its place, but only with something to show: never for a row nobody chose.
    private var coversTable: Bool {
        compact && (workspace.side == .chat || workspace.side == .row && workspace.current?.browser?.selected != nil)
    }

    var body: some View {
        Group {
            if store.visibleSchema == nil { DataPage(store: store) } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if let problem = store.problem { ErrorBanner(message: problem) { store.problem = nil } }
                        DataHeading(store: store, showsDetails: $showsDetails).frame(minHeight: Control.height)
                            .padding(.horizontal, Space.page).padding(.top, Space.s)
                        DataTabStrip(workspace: workspace)
                        if coversTable {
                            side.paneCard().padding(.horizontal, Space.page).padding(.bottom, Space.s)
                        } else {
                            tab.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    if workspace.side != nil, !compact {
                        side.frame(width: DataPane.sideWidth).paneCard().padding([.trailing, .bottom], Space.s)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .onChange(of: workspace.currentID) {
                    if compact { workspace.side = nil }
                }
                // Nothing to show for a row: closed for good, or the empty panel would come back in a wider window.
                .onChange(of: width > 0 && compact && workspace.side == .row && !coversTable, initial: true) { _, empty in
                    if empty { workspace.side = nil }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .sheet(isPresented: $store.asksForKey) { DataKeySheet(store: store) }
                .motion(Motion.standard, value: workspace.side)
            }
        }
        .task { await store.open(); workspace.openFirst() }
        .onChange(of: store.schema == nil) { workspace.openFirst() }
    }

    private var side: some View {
        DataSidePanel(store: store, workspace: workspace)
    }

    @ViewBuilder private var tab: some View {
        if let current = workspace.current {
            switch current.content {
            case .table(let browser): DataTableView(store: store, browser: browser).id(current.id)
            case .query(let console): DataQueryView(store: store, console: console).id(current.id)
            }
        } else {
            EmptyState(symbol: "tablecells", title: String(localized: "Nothing open"), message: String(localized: "Pick a table on the left, or write a query."),
                       action: (String(localized: "New Query"), false, { workspace.newQuery() }))
        }
    }
}

/// Open tables and queries. The one in front has the page's tone.
struct DataTabStrip: View {
    let workspace: DataWorkspace
    @Environment(\.productTone) private var tone
    @Namespace private var space

    var body: some View {
        HStack(spacing: Space.xxs) {
            ScrollView(.horizontal) {
                HStack(spacing: Space.xxs) { ForEach(workspace.tabs) { DataTab(tab: $0, workspace: workspace, space: space) } }
            }
            .scrollIndicators(.never)
            Button("New Query", systemImage: "plus") { workspace.newQuery() }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .frame(width: Control.chipHeight, height: Control.chipHeight).contentShape(Rectangle()).hoverFill(outset: 0)
                .keyboardShortcut("t").help("New Query (⌘T)")
            if workspace.current?.browser != nil {
                Button("Chat", systemImage: "bubble.left") {
                    workspace.side = workspace.side == .chat ? nil : .chat
                }
                .buttonStyle(.plain).font(.callout.weight(.medium))
                .foregroundStyle(workspace.side == .chat ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.secondary))
                .padding(.horizontal, Space.s).frame(height: Control.chipHeight).contentShape(Rectangle()).hoverFill(outset: 0)
                .help(workspace.side == .chat ? "Hide Chat" : "Open Chat")
                .accessibilityLabel(workspace.side == .chat ? Text("Hide Chat") : Text("Open Chat"))
                .accessibilityIdentifier("database-chat-toggle")
            }
        }
        .padding(.horizontal, Space.page).padding(.vertical, Space.xs)
        .motion(Motion.snappy, value: workspace.currentID)
        .motion(Motion.standard, value: workspace.tabs)
    }
}

private struct DataTab: View {
    let tab: DataWorkspace.Tab
    let workspace: DataWorkspace
    let space: Namespace.ID
    @Environment(\.productTone) private var tone
    @State private var hovered = false

    var body: some View {
        let selected = workspace.currentID == tab.id
        HStack(spacing: Space.xs) {
            Image(systemName: tab.symbol).font(.subheadline).foregroundStyle(selected ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
            Text(tab.title).font(.callout.weight(selected ? .semibold : .regular)).lineLimit(1).frame(maxWidth: DataPane.tabWidth).fixedSize()
            Button("Close \(tab.title)", systemImage: "xmark") { workspace.close(tab.id) }.labelStyle(.iconOnly).buttonStyle(.plain).imageScale(.small)
                .foregroundStyle(.secondary).opacity(hovered || selected ? 1 : 0).hoverFill(radius: Space.xxs, outset: 2)
        }
        .foregroundStyle(selected ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.secondary))
        .padding(.horizontal, Space.s).frame(height: Control.chipHeight)
        .background { if selected { RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(tone.soft).matchedGeometryEffect(id: "tab", in: space) } }
        .contentShape(Rectangle()).onTapGesture { workspace.currentID = tab.id }.onHover { hovered = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(tab.title).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { workspace.currentID = tab.id }
    }
}
