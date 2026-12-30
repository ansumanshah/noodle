import Foundation
import NoodleData
import Observation

/// What is open: tables and queries, each in a tab of its own.
@MainActor @Observable
final class DataWorkspace {
    struct Tab: Identifiable, Equatable {
        enum Content { case table(DataBrowser), query(DataConsole) }
        let id = UUID()
        let content: Content
        static func == (a: Tab, b: Tab) -> Bool { a.id == b.id }

        @MainActor var browser: DataBrowser? { if case .table(let browser) = content { browser } else { nil } }
        @MainActor var console: DataConsole? { if case .query(let console) = content { console } else { nil } }
        @MainActor var title: String { browser?.table ?? console?.title ?? "" }
        var symbol: String { if case .table = content { "tablecells" } else { "chevron.left.forwardslash.chevron.right" } }
    }
    enum Side: String { case row, chat }

    private(set) var tabs: [Tab] = []
    var currentID: UUID?
    /// What the right side shows; nil while it is closed.
    var side: Side?

    @ObservationIgnored private var schema: DataSchema?
    @ObservationIgnored private var clock: () -> DataClock = { .now() }
    @ObservationIgnored private var model: DataModel?
    @ObservationIgnored private var rows: AskData.Rows?

    var current: Tab? { tabs.first { $0.id == currentID } }

    func use(_ schema: DataSchema, clock: @escaping () -> DataClock, model: DataModel?, rows: @escaping AskData.Rows) {
        (self.schema, self.clock, self.model, self.rows) = (schema, clock, model, rows)
        for tab in tabs { tab.browser?.use(schema, clock: clock, model: model, rows: rows) }
        tabs.removeAll { $0.browser != nil && $0.browser?.table == nil }
        if current == nil { currentID = tabs.first?.id }
    }

    func forget(keepingDrafts: Bool = false) {
        for tab in tabs { tab.browser?.forget(); tab.console?.clearResult() }
        tabs.removeAll { !keepingDrafts || $0.console == nil }
        if current == nil { currentID = tabs.first?.id }
        (side, schema, model, rows) = (nil, nil, nil, nil)
    }

    /// Goes to the table's tab, or opens one.
    func open(_ table: String) {
        if let known = tabs.first(where: { $0.browser?.table == table }) { currentID = known.id; return }
        guard let schema, let rows else { return }
        let browser = DataBrowser()
        browser.use(schema, clock: clock, model: model, rows: rows)
        browser.open(table)
        add(.table(browser))
    }

    /// The page never opens empty: the table with the people, or the first one.
    func openFirst() { if tabs.isEmpty, let first = schema?.people ?? schema?.tables.first?.name { open(first) } }

    func newQuery(_ text: String = "", generatedTitles: [String]? = nil) {
        add(.query(DataConsole(text: text, number: tabs.count { $0.console != nil } + 1, generatedTitles: generatedTitles)))
    }

    func add(_ content: Tab.Content) {
        let tab = Tab(content: content)
        // Beside the one it came from.
        tabs.insert(tab, at: tabs.firstIndex { $0.id == currentID }.map { $0 + 1 } ?? tabs.count)
        currentID = tab.id
    }

    func close(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].browser?.stop(); tabs[i].console?.stop()
        tabs.remove(at: i)
        if currentID == id { currentID = tabs.indices.contains(i) ? tabs[i].id : tabs.last?.id }
    }
}
