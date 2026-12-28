import Foundation

/// The tables Noodle may use, as read from the database.
public struct DataSchema: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public enum Kind: String, Sendable { case text, number, bool, time, day, other }
        public var name: String
        public var type: String
        public var kind: Kind
        /// A time saved without its zone, which apps save in UTC.
        public var isZoneless = false
        /// How SQLite keeps this time. It has no type for one.
        public enum Clock: Equatable, Sendable { case text, seconds, milliseconds, mixed }
        public var clock = Clock.text
        public var nullable = false
        public var note: String?
        /// Local choices, including enum labels. Only sharedValues may be sent to the model.
        public var values: [String]?
        /// Whether `values` is all of them.
        public var valuesAreComplete = true
        public init(name: String, type: String, kind: Kind) { self.name = name; self.type = type; self.kind = kind }
    }
    /// The one row of another table a row points to.
    public struct Parent: Equatable, Sendable {
        public var table: String
        public var column: String
        public var key: String
        /// Other columns point to the same table, such as who made an order beside who bought.
        public var isOneOfSeveral = false
        public init(table: String, column: String, key: String) { self.table = table; self.column = column; self.key = key }
    }
    public struct Table: Equatable, Sendable {
        /// `orders`, or `billing.orders` outside `public`.
        public var name: String
        public var schema: String
        public var relation: String
        public var columns: [Column]
        public var parents: [Parent] = []
        public var key = "id"
        /// Several rows can have the same `key`, as when each company has its own user 1.
        public var keyRepeats = false
        public var time: String?
        public var rows: Int
        /// `alone`: only one schema is read, so its name says nothing.
        public init(schema: String, relation: String, columns: [Column], rows: Int, alone: Bool = false) {
            self.schema = schema; self.relation = relation; self.columns = columns; self.rows = rows
            name = alone || schema == "public" ? relation : "\(schema).\(relation)"
        }
        public func column(_ name: String) -> Column? { columns.first { $0.name == name } }
        func parent(_ table: String) -> Parent? { parents.first { $0.table == table } }
        /// One link per table: of several, the likeliest, marked so an answer can say which was used.
        mutating func link(_ new: Parent) {
            guard let i = parents.firstIndex(where: { $0.table == new.table }) else { parents.append(new); return }
            // The same link declared twice is no choice.
            guard parents[i].column != new.column else { return }
            if DataSchema.linkRank(new.column) < DataSchema.linkRank(parents[i].column) { parents[i] = new }
            parents[i].isOneOfSeveral = true
        }
    }

    public var tables: [Table]
    public var engine = DataEngine.postgres
    /// The table with one row per person.
    public var people: String?
    /// Tables left out because there were too many.
    public var leftOut = 0
    public init(tables: [Table], people: String? = nil) { self.tables = tables; self.people = people }

    public func table(_ name: String) -> Table? { tables.first { $0.name == name } }

    /// `users.country` or `billing.orders.total`: the table, then the column after the last dot.
    static func split(_ field: String, in table: String) -> (table: String, column: String) {
        guard let dot = field.lastIndex(of: ".") else { return (table, field) }
        return (String(field[..<dot]), String(field[field.index(after: dot)...]))
    }
    public func column(_ field: String, in table: String = "") -> Column? {
        let (name, column) = Self.split(field, in: table)
        return self.table(name)?.column(column)
    }

    /// The only thing about the database Claude is given. The app shows this same text under "What Claude Sees".
    public var description: String {
        tables.map { table in
            var lines = ["\(table.name) (\(table.rows) rows, time: \(table.time ?? "none"))"]
            for column in table.columns {
                // A compound ClickHouse type such as Array(Enum8(...)) contains the labels verbatim.
                let type = engine == .clickhouse && column.kind == .other ? String(column.type.prefix { $0 != "(" }) : column.type
                var facts = [type]
                if let parent = table.parents.first(where: { $0.column == column.name }) { facts.append("one \(parent.table) row") }
                if let values = column.sharedValues(in: table.relation) {
                    facts.append("values: " + values.joined(separator: ", ") + (column.valuesAreComplete ? "" : ", and others"))
                }
                if column.nullable { facts.append("can be empty") }
                if let note = column.note, Self.canShare(note: note) { facts.append(note) }
                lines.append("  \(table.name).\(column.name): " + facts.joined(separator: "; "))
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    // MARK: Guesses a person can correct

    static let peopleNames = ["users", "user", "customers", "customer", "members", "member", "accounts", "account", "profiles", "people", "players", "subscribers"]

    /// The table most likely to hold one row per person: by name first, then the one most tables point to.
    static func guessPeople(_ tables: [Table]) -> String? {
        func pointers(_ name: String) -> Int { tables.count { $0.parent(name) != nil } }
        func bare(_ table: Table) -> String {
            let name = table.relation.lowercased()
            return peopleNames.contains(name) ? name : name.split(separator: "_").last.map(String.init) ?? name
        }
        let named = tables.compactMap { table in peopleNames.firstIndex(of: bare(table)).map { (table, $0) } }
        let best = named.max { a, b in (pointers(a.0.name), -a.1) < (pointers(b.0.name), -b.1) }
        return best?.0.name ?? tables.filter { pointers($0.name) > 0 }.max { pointers($0.name) < pointers($1.name) }?.name
    }

    static func guessTime(_ columns: [Column]) -> String? {
        let times = columns.filter { $0.kind == .time || $0.kind == .day }
        let known = ["createdat", "insertedat", "startedat", "occurredat", "timestamp", "created", "createdon", "datecreated", "datejoined", "date", "time", "ts"]
        let plain = { (column: Column) in column.name.lowercased().replacingOccurrences(of: "_", with: "") }
        for name in known { if let found = times.first(where: { plain($0) == name }) { return found.name } }
        return times.first { !$0.nullable && plain($0) != "updatedat" }?.name
    }

    /// Joined by an id that several rows have, an order would be counted once for each of them.
    static func dropLinksToRepeats(_ tables: inout [Table]) {
        let repeats = tables.filter(\.keyRepeats)
        for i in tables.indices { tables[i].parents.removeAll { link in repeats.contains { $0.name == link.table && $0.key == link.key } } }
    }

    /// Links many apps keep only in code: `user_id` or `userId` beside a `users` table.
    static func addLinksByName(_ tables: inout [Table]) {
        let named = Dictionary(grouping: tables) { $0.relation.lowercased() }
        for i in tables.indices {
            for column in tables[i].columns where !tables[i].parents.contains(where: { $0.column == column.name }) {
                let name = column.name
                let stem = name.lowercased().hasSuffix("_id") ? String(name.dropLast(3)) : name.hasSuffix("Id") ? String(name.dropLast(2)) : ""
                let low = stem.lowercased()
                // The table beside it, or the only one of that name: never one of several.
                func beside(_ name: String) -> Table? {
                    let found = named[name] ?? []
                    return found.first { $0.schema == tables[i].schema } ?? (found.count == 1 ? found[0] : nil)
                }
                guard !low.isEmpty, let parent = beside(low + "s") ?? beside(low) ?? beside(String(low.dropLast()) + "ies"), parent.name != tables[i].name, !parent.keyRepeats,
                      let key = parent.column(parent.key), key.type == column.type, tables[i].parent(parent.name) == nil else { continue }
                tables[i].parents.append(Parent(table: parent.name, column: name, key: parent.key))
            }
        }
    }
}
