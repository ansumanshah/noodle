import Foundation
import NoodleCore

/// A table as someone looks through it: which rows, and in which order.
public struct DataBrowse: Equatable, Sendable {
    public struct Order: Equatable, Sendable {
        public var column: String
        public var ascending: Bool
        public init(column: String, ascending: Bool) { self.column = column; self.ascending = ascending }
    }
    public var table: String
    public var conditions: [DataCondition] = []
    /// nil is the table's own order: the newest first, or the highest key.
    public var order: Order?
    public init(table: String, conditions: [DataCondition] = [], order: Order? = nil) { self.table = table; self.conditions = conditions; self.order = order }

    public static let pageSize = 200
    /// A cell shows the start of a long text. Whole ones would make a page of documents slow to read.
    static let longest = 2_000

    public func order(in table: DataSchema.Table) -> Order? {
        order ?? (table.time ?? (table.column(table.key) == nil ? nil : table.key)).map { Order(column: $0, ascending: false) }
    }

    /// One page of rows, every column in the order of the table.
    public func sql(_ schema: DataSchema, _ clock: DataClock, offset: Int = 0, limit: Int = pageSize) throws -> String {
        let source = try DataSource(schema, table, "a", clock.zone), engine = schema.engine, columns = source.table.columns
        let shown = try columns.enumerated().map { i, column in
            let value = try source.column(column.name)
            let cell = [.number, .bool].contains(column.kind) ? value : "\(engine == .sqlserver ? "substring" : "substr")(\(engine.label(value, .text)), 1, \(Self.longest))"
            return "\(cell) c\(i)"
        }
        let found = try clause(source)
        var sql = "select \(shown.joined(separator: ", ")) from \(source.sql)\(found)"
        if let order = order(in: source.table), let column = source.table.column(order.column) {
            // The stored value, not the shown one, so an index can be used.
            func by(_ column: DataSchema.Column, _ nullable: Bool) -> String {
                let stored = "a.\(engine.name(column.name))", raw = column.type == "uuid" ? stored : engine.readable(stored, column), way = order.ascending ? "asc" : "desc"
                // Nothing comes last by itself when the highest is first.
                if engine == .sqlserver { return (nullable && order.ascending ? "case when \(raw) is null then 1 else 0 end, " : "") + "\(raw) \(way)" }
                return !nullable ? "\(raw) \(way)" : engine == .mysql ? "\(raw) is null, \(raw) \(way)" : "\(raw) \(way) nulls last"
            }
            sql += " order by " + by(column, column.nullable)
            // Rows that are equal keep one order, so no row is on two pages.
            if column.name != source.table.key, let key = source.table.column(source.table.key) { sql += ", " + by(key, false) }
        }
        return sql + engine.page(limit, offset: offset, isOrdered: order(in: source.table).flatMap { source.table.column($0.column) } != nil)
    }

    /// How many rows there are, with these conditions.
    public func countSQL(_ schema: DataSchema, _ clock: DataClock) throws -> String {
        let source = try DataSource(schema, table, "a", clock.zone), found = try clause(source)
        return "select \(schema.engine.allRows) c0 from \(source.sql)\(found)"
    }

    private func clause(_ source: DataSource) throws -> String {
        let found = try source.conditions(conditions, time: source.table.time)
        return found.isEmpty ? "" : " where " + found.joined(separator: " and ")
    }

    // MARK: Words

    /// What a few plain words mean without asking anyone: a value a column is known to hold, or the key of a row.
    public static func known(_ text: String, in table: DataSchema.Table) -> [DataCondition]? {
        let words = text.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty, words.count <= 4 else { return nil }
        if words.count == 1, Int64(words[0]) != nil, table.column(table.key)?.kind == .number { return [.field("\(table.name).\(table.key)", .is, [.text(words[0])])] }
        var found: [DataCondition] = []
        for word in words {
            let places = table.columns.compactMap { column in column.values?.first { $0.lowercased() == word }.map { (column.name, $0) } }
            // A word two columns hold could mean either.
            guard places.count == 1 else { return nil }
            found.append(.field("\(table.name).\(places[0].0)", .is, [.text(places[0].1)]))
        }
        return found
    }

    /// The rows someone described. Claude is told about the tables, never what is in the rows.
    public static func ask(_ text: String, table: String, schema: DataSchema, clock: DataClock, model: DataModel) async throws -> DataBrowse {
        let system = """
        You turn a description of rows in one table into choices. Code turns your choices into SQL. Reply with one JSON object and nothing else.

        \(schema.description)

        The table is \(table). A field is written table.column. Its own fields can be used, and those of the one row it points to.
        {"where": [CONDITION], "sort": {"field": "\(table).column", "order": "highest|lowest"} or null}
        CONDITION: {"field": "...", "op": "is|is_not|more_than|less_than|at_least|at_most|is_empty|is_not_empty", "values": [...]}
        or what the row's person did: {"op": "did|did_not", "source": "table", "where": [CONDITION], "times": 1, "within_days": null, "period": null}.
        Sort only by a field of \(table). Fields ending in _cents are cents: 50 dollars is 5000.
        Today is \(clock.today.text), in \(clock.zone). A day is written YYYY-MM-DD.
        If the tables hold nothing that tells these rows apart, reply {"cannot": "why"}.
        """
        var messages = [DataMessage(role: .user, text: text)]
        for attempt in 0..<2 {
            let reply = try await model.reply(system, messages)
            do {
                let found = try DataBrowse(reply: reply, table: table)
                _ = try found.sql(schema, clock)
                return found
            } catch let problem as DataRefusal where attempt == 0 {
                messages += [DataMessage(role: .assistant, text: reply), DataMessage(role: .user, text: "That does not work: \(problem.message). Reply with the corrected JSON object.")]
            }
        }
        throw DataRefusal(String(localized: "Claude could not turn that into a filter. Try other words."))
    }
}
