import AppKit
import NoodleData
import SwiftUI

/// Connected databases, grouped by where they live, with their tables under each.
struct SidebarDatabases: View {
    let connections: DataConnections
    let tone: WorkspaceStyle.Tone
    /// The row that is selected, as an id of the sidebar.
    let selected: String?
    /// Tables show right now, not the Ask page.
    let showsTables: Bool
    var search = ""
    let open: (String) -> Void

    static let addID = "database-add"
    private static let prefix = "database:", tablePrefix = "table:"
    static func id(_ store: DataStore) -> String { prefix + store.id.uuidString }
    static func id(_ table: String, in store: DataStore) -> String { tablePrefix + store.id.uuidString + ":" + table }

    private struct Entry: Identifiable {
        let store: DataStore
        let tables: [DataSchema.Table]
        let folded: Bool
        var id: UUID { store.id }
    }

    /// Use the same visible rows for drawing and arrow keys. Search peeks into folded connections.
    private static func groups(_ connections: DataConnections, search: String) -> [(place: DataPlace, entries: [Entry])] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return connections.groups.compactMap { group in
            let entries = group.stores.compactMap { store -> Entry? in
                let folded = term.isEmpty && connections.folded.contains(store.id)
                var tables = folded ? [] : store.visibleSchema?.tables ?? []
                if !term.isEmpty {
                    tables = tables.filter { $0.name.localizedStandardContains(term) }
                    if tables.isEmpty { return nil }
                }
                return Entry(store: store, tables: tables, folded: folded)
            }
            return entries.isEmpty ? nil : (group.place, entries)
        }
    }

    static func rowIDs(_ connections: DataConnections, search: String = "") -> [String] {
        guard !connections.stores.isEmpty else { return [] }
        let entries = groups(connections, search: search).flatMap(\.entries)
        return entries.flatMap { entry in
            [id(entry.store)] + entry.tables.map { id($0.name, in: entry.store) }
        } + [addID]
    }

    static func selected(_ connections: DataConnections, on route: Route) -> String {
        if connections.isAdding { return addID }
        guard route == .tables, !connections.stores.isEmpty else { return Route.data.rawValue }
        let store = connections.current
        // A table put away with its database is shown by the database.
        guard !connections.folded.contains(store.id), let table = store.workspace.current?.browser?.table else { return id(store) }
        return id(table, in: store)
    }

    /// The page to go to, or nil when the id is not one of these.
    static func open(_ value: String, _ connections: DataConnections) -> Route? {
        if value == addID { connections.add(); return .data }
        for store in connections.stores {
            if value == id(store) {
                connections.select(store)
                return .tables
            }
            let start = id("", in: store)
            if value.hasPrefix(start) {
                connections.select(store)
                connections.fold(store, false)
                store.workspace.open(String(value.dropFirst(start.count)))
                return .tables
            }
        }
        return nil
    }

    /// A click on the database in front puts its tables away, or brings them back. The second half of a double-click does nothing.
    private func click(_ store: DataStore) {
        guard showsTables, connections.current === store else { return open(Self.id(store)) }
        if (NSApp.currentEvent?.clickCount ?? 1) < 2 { connections.fold(store) }
    }

    var body: some View {
        let groups = Self.groups(connections, search: search)
        if groups.isEmpty, !search.isEmpty {
            Text("No matching tables").foregroundStyle(.secondary).listRowInsets(SidebarRow.insets)
        }
        ForEach(groups, id: \.place) { group in
            Text(group.place.title).font(.subheadline.weight(.semibold))
                .foregroundStyle(group.place == .production ? AnyShapeStyle(Status.errorInk) : AnyShapeStyle(.secondary))
                .padding(.top, Space.s).listRowInsets(SidebarRow.insets)
                .accessibilityAddTraits(.isHeader)
            ForEach(group.entries) { entry in
                let store = entry.store
                let isFolded = entry.folded
                let schema = store.visibleSchema
                SidebarRow(title: store.title, symbol: "cylinder.split.1x2", tone: tone, selected: selected == Self.id(store),
                           badge: isFolded ? schema.map { "\($0.tables.count)" } : nil,
                           detail: isFolded ? String(localized: "\(schema?.tables.count ?? 0) tables, hidden") : group.place.title,
                           compactTitle: isFolded ? store.title : nil) { click(store) }
                    .id(Self.id(store)).help(store.address?.description ?? store.title)
                ForEach(entry.tables, id: \.name) { table in
                    let count = String(localized: "\(table.rows) rows")
                    SidebarRow(title: table.name, symbol: table.name == schema?.people ? "person.2" : "tablecells", tone: tone,
                               selected: selected == Self.id(table.name, in: store), nested: true,
                               badge: DataFormat.short(Double(table.rows), .number), detail: count,
                               compactTitle: table.name) { open(Self.id(table.name, in: store)) }
                        .help(Text(verbatim: "\(table.name) · \(count)"))
                        .id(Self.id(table.name, in: store))
                }
            }
        }
        if !connections.stores.isEmpty {
            SidebarRow(title: String(localized: "Connect a Database"), symbol: "plus", tone: tone, selected: selected == Self.addID,
                       compactTitle: String(localized: "Connect…")) { open(Self.addID) }
                .help("Connect a Database…")
                .padding(.top, Space.m).id(Self.addID)
        }
    }
}
