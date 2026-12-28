import Foundation
import NoodleCore
import NoodleData
import Observation

/// One table at a time, a page of rows after another.
@MainActor @Observable
final class DataBrowser {
    enum Work: Equatable { case asking, reading, more }

    /// Nobody scrolls further than this, and every row kept takes memory. A filter or another order reaches the rest.
    static let most = 10_000

    private(set) var schema: DataSchema?
    private(set) var browse: DataBrowse?
    private(set) var rows: [[JSONValue]] = []
    /// Rows with these conditions; nil until counted.
    private(set) var total: Int?
    private(set) var hasMore = false
    private(set) var work: Work?
    private(set) var selected: Int?
    /// The rows around the selected one, by table.
    private(set) var links: [DataLink] = []
    var words = ""
    var problem: String?
    /// Goes up with every new set of rows, so the list starts at the top.
    private(set) var round = 0

    @ObservationIgnored private var clock: () -> DataClock = { .now() }
    @ObservationIgnored private var model: DataModel?
    @ObservationIgnored private var read: AskData.Rows?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    /// On its own, so that asking for more rows does not stop it.
    @ObservationIgnored private var counting: Task<Void, Never>?
    /// Where someone was before following a link.
    private(set) var before: [DataBrowse] = []

    var table: String? { browse?.table }
    var shown: DataSchema.Table? { table.flatMap { schema?.table($0) } }
    var order: DataBrowse.Order? { shown.flatMap { browse?.order(in: $0) } }

    func use(_ schema: DataSchema, clock: @escaping () -> DataClock, model: DataModel?, rows: @escaping AskData.Rows) {
        (self.schema, self.clock, self.model, read) = (schema, clock, model, rows)
        if let table, schema.table(table) == nil { browse = nil }
        if browse != nil { reload() }
    }

    func forget() {
        job?.cancel(); looking?.cancel(); counting?.cancel()
        (model, hasMore) = (nil, false)
        (schema, browse, rows, total, selected, links, words, problem, work, before, read) = (nil, nil, [], nil, nil, [], "", nil, nil, [], nil)
    }

    // MARK: Choosing rows

    func open(_ table: String) {
        guard browse?.table != table || browse?.conditions.isEmpty == false else { return }
        before = []
        show(DataBrowse(table: table))
    }

    /// The table the page opens with: the one with the people, or the first.
    func openFirst() { if browse == nil, let first = schema?.people ?? schema?.tables.first?.name { open(first) } }

    private func show(_ next: DataBrowse) {
        (browse, words) = (next, "")
        reload()
    }

    func sort(_ column: String, ascending: Bool) {
        guard order != .init(column: column, ascending: ascending) else { return }
        browse?.order = .init(column: column, ascending: ascending)
        reload()
    }

    func remove(_ condition: DataCondition) { browse?.conditions.removeAll { $0 == condition }; reload() }

    func add(_ condition: DataCondition) {
        guard browse?.conditions.contains(condition) == false else { return }
        browse?.conditions.append(condition)
        reload()
    }

    func back() { if let last = before.popLast() { show(last) } }

    /// From an order to its customer, or from a customer to their orders.
    func follow(_ link: DataLink) {
        guard let condition = link.condition, let browse else { return }
        before.append(browse)
        show(DataBrowse(table: link.table, conditions: [condition]))
    }

    var draft: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The notice and Return must use the same decision, including for ambiguous values.
    var localFilter: [DataCondition]? {
        guard let shown, !draft.isEmpty else { return nil }
        return DataBrowse.known(draft, in: shown)
    }

    /// Known values and row numbers are found here. Anything else is Claude's to put into choices.
    /// `false` when that needs a key first.
    func find(hasKey: Bool) -> Bool {
        let text = draft
        guard !text.isEmpty, let schema, let shown else { return true }
        if let known = localFilter {
            words = ""
            browse?.conditions.removeAll { old in known.contains { Self.sameField($0, old) } }
            browse?.conditions += known
            reload()
            return true
        }
        guard hasKey, let model else { return false }
        let clock = clock()
        start(.asking) { browser in
            let found = try await DataBrowse.ask(text, table: shown.name, schema: schema, clock: clock, model: model)
            try Task.checkCancellation()
            (browser.browse, browser.words) = (found, "")
            try await browser.load()
        }
        return true
    }

    private static func sameField(_ a: DataCondition, _ b: DataCondition) -> Bool {
        if case .field(let one, _, _) = a, case .field(let other, _, _) = b { one == other } else { false }
    }

    func stop() { job?.cancel(); counting?.cancel(); work = nil }

    // MARK: Reading

    func reload() { start(.reading) { try await $0.load() } }

    private func load() async throws {
        guard let schema, let browse, let read else { return }
        let clock = clock(), found = try await read(try browse.sql(schema, clock), clock.zone)
        try Task.checkCancellation()
        (rows, hasMore, selected, links, work) = (found, found.count == DataBrowse.pageSize, nil, [], nil)
        // A short page is the whole answer; the size of a table is known already.
        total = !hasMore ? found.count : browse.conditions.isEmpty ? shown?.rows : nil
        round += 1
        guard total == nil else { return }
        counting = Task { [weak self] in
            let counted = try? await read(try browse.countSQL(schema, clock), clock.zone).first?.first?.int
            if !Task.isCancelled { self?.total = counted.map { Int($0) } }
        }
    }

    /// The next page, when the last row comes into view.
    func readMore() {
        guard hasMore, work == nil, let schema, let browse, let read else { return }
        let clock = clock(), offset = rows.count
        start(.more, keeps: true) { browser in
            let found = try await read(try browse.sql(schema, clock, offset: offset), clock.zone)
            try Task.checkCancellation()
            browser.rows += found
            browser.hasMore = found.count == DataBrowse.pageSize && browser.rows.count < Self.most
        }
    }

    private func start(_ kind: Work, keeps: Bool = false, _ body: @escaping @MainActor (DataBrowser) async throws -> Void) {
        job?.cancel()
        if !keeps { looking?.cancel(); counting?.cancel() }
        (work, problem) = (kind, nil)
        job = Task { [weak self] in
            guard let self else { return }
            do { try await body(self) } catch { if !Task.isCancelled, !(error is CancellationError) { problem = error.localizedDescription } }
            if !Task.isCancelled { work = nil }
        }
    }

    // MARK: One row

    func select(_ row: Int?) {
        guard selected != row else { return }
        looking?.cancel()
        (selected, links) = (row, [])
        guard let row, rows.indices.contains(row), let schema, let shown, let read else { return }
        let clock = clock(), values = rows[row]
        links = DataLink.around(values, in: shown, schema)
        looking = Task { [weak self] in
            for (i, link) in (self?.links ?? []).enumerated() {
                guard let browse = link.browse else { continue }
                let found = link.isParent ? try? await read(try browse.sql(schema, clock, limit: 1), clock.zone).first : nil
                let count = link.isParent ? nil : try? await read(try browse.countSQL(schema, clock), clock.zone).first?.first?.int
                guard !Task.isCancelled, let self, links.indices.contains(i), links[i].id == link.id else { return }
                links[i].row = found
                links[i].count = count.map { Int($0) }
            }
        }
    }

    func settle() async { await job?.value; await counting?.value; await looking?.value }

    /// For the demo page and its pictures.
    func fill(_ schema: DataSchema, _ browse: DataBrowse, rows: [[JSONValue]], total: Int, selected: Int? = nil, links: [DataLink] = []) {
        (self.schema, self.browse, self.rows, self.total, self.selected, self.links) = (schema, browse, rows, total, selected, links)
    }
}

/// Another table's rows that belong to one row: the customer of an order, or the orders of a customer.
struct DataLink: Identifiable, Equatable {
    var table: String
    var column: String
    var isParent: Bool
    var condition: DataCondition?
    var row: [JSONValue]?
    var count: Int?
    var id: String { "\(table).\(column).\(isParent)" }
    var browse: DataBrowse? { condition.map { DataBrowse(table: table, conditions: [$0]) } }

    static func around(_ values: [JSONValue], in table: DataSchema.Table, _ schema: DataSchema) -> [DataLink] {
        func value(_ name: String) -> DataValue? {
            guard let i = table.columns.firstIndex(where: { $0.name == name }), values.indices.contains(i) else { return nil }
            let raw = RowGrid.Cell.raw(values[i])
            return raw.isEmpty ? nil : .text(raw)
        }
        let parents = table.parents.compactMap { parent in
            value(parent.column).map { DataLink(table: parent.table, column: parent.column, isParent: true, condition: .field("\(parent.table).\(parent.key)", .is, [$0])) }
        }
        let children = table.keyRepeats ? [] : schema.tables.flatMap { other in
            other.parents.filter { $0.table == table.name }.compactMap { link in
                value(link.key).map { DataLink(table: other.name, column: link.column, isParent: false, condition: .field("\(other.name).\(link.column)", .is, [$0])) }
            }
        }
        return parents + children
    }
}
