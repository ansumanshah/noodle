import Foundation

extension DataValue {
    var sql: String {
        switch self {
        case .text(let text): DataEngine.postgres.text(text)
        case .number(let number): number.isFinite ? text : "null"
        case .bool(let bool): bool ? "true" : "false"
        }
    }
}

/// One table in a question, with the parents it can reach through its own columns.
final class DataSource {
    let schema: DataSchema
    let table: DataSchema.Table
    let alias: String
    let zone: String
    var engine: DataEngine { schema.engine }
    private var joined: [(parent: DataSchema.Parent, alias: String)] = []
    /// What other tables say about each person or row, worked out once and joined. ClickHouse cannot look things up row by row.
    private var looked: [String] = []

    init(_ schema: DataSchema, _ name: String, _ alias: String, _ zone: String) throws {
        guard let table = schema.table(name) else { throw DataRefusal("there is no table \(name); tables: \(schema.tables.map(\.name).joined(separator: ", "))") }
        if schema.engine == .sqlserver, DataZone.windows(zone) == nil { throw DataRefusal(String(localized: "SQL Server has no name for the time zone \(zone). Choose a city near you in Date & Time in System Settings.")) }
        self.schema = schema; self.table = table; self.alias = alias; self.zone = zone
    }

    func definition(_ field: String) throws -> DataSchema.Column {
        guard let column = schema.column(field, in: table.name) else { throw DataRefusal("there is no field \(field)") }
        return column
    }

    /// A correction can go back to the model. Only suggest values present in its original description.
    func invalidValue(_ wrong: String, for field: String, column: DataSchema.Column) -> DataRefusal {
        let owner = DataSchema.split(field, in: table.name).table
        let reason = "\(field) is never \(wrong)"
        guard let values = column.sharedValues(in: schema.table(owner)?.relation ?? owner) else { return DataRefusal(reason) }
        return DataRefusal("\(reason); its values: \(values.joined(separator: ", "))")
    }

    /// The field as SQL. Times come out as the person's own wall clock.
    func column(_ field: String) throws -> String {
        let (found, raw) = (try definition(field), try stored(field))
        return [.time, .day].contains(found.kind) ? engine.local(raw, found, zone) : engine.readable(raw, found)
    }
    private func stored(_ field: String) throws -> String {
        let (owner, name) = DataSchema.split(field, in: table.name)
        return "\(try alias(for: owner, field)).\(engine.name(name))"
    }

    private func alias(for owner: String, _ field: String) throws -> String {
        if owner == table.name { return alias }
        if let known = joined.first(where: { $0.parent.table == owner }) { return known.alias }
        guard let parent = table.parent(owner) else {
            let reachable = table.parents.map(\.table).joined(separator: ", ")
            throw DataRefusal("\(field) cannot be used with \(table.name); use its own fields or those of \(reachable.isEmpty ? "nothing else" : reachable)")
        }
        joined.append((parent, "\(alias)_\(joined.count)"))
        return "\(alias)_\(joined.count - 1)"
    }

    func number(_ field: String) throws -> String {
        guard try definition(field).kind == .number else { throw DataRefusal("\(field) is not a number") }
        return try column(field) + (field.lowercased().hasSuffix("_cents") ? " / \(engine.hundred)" : "")
    }

    /// Whether a number column holds money, by its name.
    static func isMoney(_ field: String) -> Bool {
        let name = field.lowercased().split(separator: ".").last.map(String.init) ?? field
        return ["_cents", "fee", "fees"].contains(where: name.hasSuffix) || name.hasPrefix("fee_") || ["amount", "price", "revenue", "cost", "total_paid"].contains(where: name.contains)
    }

    func person() throws -> String {
        guard let people = schema.people else { throw DataRefusal("no table holds one row per person, so count rows") }
        if table.name == people, table.keyRepeats { throw DataRefusal("\(people) rows cannot be told apart by \(table.key) alone, so count rows") }
        if table.name == people { return "\(alias).\(engine.name(table.key))" }
        guard let parent = table.parent(people) else { throw DataRefusal("\(table.name) rows do not belong to a person") }
        return "\(alias).\(engine.name(parent.column))"
    }

    func time(_ field: String? = nil) throws -> String { try column(timeField(field)) }
    /// The same moment without a wall clock, for how long something took: clocks change, hours do not.
    func instant(_ field: String? = nil) throws -> String {
        let field = try timeField(field)
        return engine.instant(try stored(field), try definition(field), zone)
    }
    private func timeField(_ field: String?) throws -> String {
        guard let field = field ?? table.time.map({ "\(table.name).\($0)" }) else { throw DataRefusal("\(table.name) has no time, so it cannot be limited to a period") }
        guard [.time, .day].contains(try definition(field).kind) else { throw DataRefusal("\(field) is not a time") }
        return field
    }

    /// Asked for last: conditions and values may have joined more parents.
    var sql: String {
        "\(engine.table(table)) \(alias)" + joined.map { join in
            guard let parent = schema.table(join.parent.table) else { return "" }
            return " left join \(engine.table(parent)) \(join.alias)"
                + " on \(join.alias).\(engine.name(join.parent.key)) = \(alias).\(engine.name(join.parent.column))"
        }.joined() + looked.joined()
    }

    /// Joins `select … p` once per person or row and gives its name.
    func lookUp(_ select: String, on key: String) -> String {
        let name = "\(alias)k\(looked.count)"
        looked.append(" left join (\(select)) \(name) on \(name).p = \(key)")
        return name
    }

    // MARK: Conditions

    func between(_ field: String?, _ period: DataPeriod) throws -> String {
        let field = try timeField(field), time = try column(field), (from, to) = (try DataDay(period.from), try DataDay(period.to))
        let near = engine.near(try stored(field), try definition(field), from: from, to: to).map { "\($0) and " } ?? ""
        return "\(near)\(time) >= \(engine.midnight(from.text, zone)) and \(time) < \(engine.midnight(to.adding(1).text, zone))"
    }

    /// A value as SQL. Yes and no, and numbers, may come written as text, which only Postgres would read the right way by itself.
    private func literal(_ value: DataValue, _ field: String, _ kind: DataSchema.Column.Kind) throws -> String {
        guard case .text(let text) = value else { return kind == .text ? engine.text(value.text) : engine.value(value) }
        switch kind {
        case .bool:
            guard let known = ["true": true, "false": false][text.lowercased()] else { throw DataRefusal("\(field) is true or false, not \(text)") }
            return engine.value(.bool(known))
        case .number:
            // As written: a long id has more digits than a number here can hold.
            guard text.wholeMatch(of: /-?[0-9]{1,60}(\.[0-9]{1,60})?/) != nil else { throw DataRefusal("\(field) is a number, not \(text)") }
            return text
        case .time, .day: return try engine.moment(value, zone)
        default: return engine.text(text)
        }
    }

    /// `time` is the row's own time, for "within 7 days of signing up".
    func conditions(_ list: [DataCondition], time: String?, depth: Int = 0) throws -> [String] {
        guard depth < 4 else { throw DataRefusal("these conditions are nested too deeply") }
        return try list.enumerated().map { i, condition in
            switch condition {
            case .field(let field, let op, let values): try compare(field, op, values)
            case .did(let did): try happened(did, index: i, time: time, depth: depth)
            }
        }
    }

    private func compare(_ field: String, _ op: DataCondition.Op, _ values: [DataValue]) throws -> String {
        let (known, column) = (try definition(field), try column(field))
        switch op {
        case .isEmpty: return "\(column) is null"
        case .isNotEmpty: return "\(column) is not null"
        case .is, .isNot:
            if known.valuesAreComplete, let all = known.values, let wrong = values.first(where: { !all.contains($0.text) }) {
                throw invalidValue(wrong.text, for: field, column: known)
            }
            if [.time, .day].contains(known.kind), engine != .postgres, values.contains(where: { wholeDay($0, known) == nil }) { throw DataRefusal("compare \(field) with whole days like 2026-12-01") }
            if !values.isEmpty, case let days = values.compactMap({ wholeDay($0, known) }), days.count == values.count {
                let inside = "(" + days.map { "\(column) >= \(engine.midnight($0.text, zone)) and \(column) < \(engine.midnight($0.adding(1).text, zone))" }.joined(separator: " or ") + ")"
                return op == .is ? inside : "(\(column) is null or not \(inside))"
            }
            let list = try values.map { try literal($0, field, known.kind) }.joined(separator: ", ")
            let inside = known.kind == .text ? engine.isOne(column, of: list) : "\(column) in (\(list))"
            return op == .is ? inside : engine.ignoresCase ? "(\(column) is null or not \(inside))" : "(\(column) is null or \(column) not in (\(list)))"
        case .moreThan, .lessThan, .atLeast, .atMost:
            guard let value = values.first, let symbol = op.symbol else { throw DataRefusal("condition on \(field) needs a value") }
            if let day = wholeDay(value, known) {
                // "After 1 December" and "up to 1 December" speak of the whole day.
                return switch op {
                case .moreThan: "\(column) >= \(engine.midnight(day.adding(1).text, zone))"
                case .atMost: "\(column) < \(engine.midnight(day.adding(1).text, zone))"
                default: "\(column) \(symbol) \(engine.midnight(day.text, zone))"
                }
            }
            return "\(column) \(symbol) \(try literal(value, field, known.kind))"
        }
    }

    private func wholeDay(_ value: DataValue, _ column: DataSchema.Column) -> DataDay? {
        [.time, .day].contains(column.kind) && value.text.count == 10 ? try? DataDay(value.text) : nil
    }

    private func happened(_ did: DataCondition.Did, index: Int, time: String?, depth: Int) throws -> String {
        let other = try DataSource(schema, did.source, "\(alias)d\(index)", zone)
        var inside = try other.conditions(did.conditions, time: try? other.time(), depth: depth + 1)
        if engine == .clickhouse {
            guard did.withinDays ?? 0 <= 0 || time != nil else { throw DataRefusal("within_days needs a table with a time") }
            if let period = did.period { inside.append(try other.between(nil, period)) }
            let whose = try other.person(), within = (did.withinDays ?? 0) > 0
            inside.append("\(whose) is not null")
            let what = within ? "groupArray(assumeNotNull(\(try other.time()))) ts" : "count(*) n"
            if within { inside.append("\(try other.time()) is not null") }
            let found = lookUp("select \(whose) p, \(what) from \(other.sql) where \(inside.joined(separator: " and ")) group by p", on: try person())
            let times = within ? "arrayCount(t -> t >= \(time ?? "") and t < \(engine.adding(did.withinDays ?? 0, to: time ?? "")), \(found).ts)" : "coalesce(\(found).n, 0)"
            return "\(did.did ? "" : "not ")(\(times) >= \(did.times))"
        }
        inside.append("\(try other.person()) = \(try person())")
        if let days = did.withinDays, days > 0 {
            guard let time else { throw DataRefusal("within_days needs a table with a time") }
            inside += ["\(try other.time()) >= \(time)", "\(try other.time()) < \(engine.adding(days, to: time))"]
        }
        if let period = did.period { inside.append(try other.between(nil, period)) }
        return "\(did.did ? "" : "not ")((select count(*) from \(other.sql) where \(inside.joined(separator: " and "))) >= \(did.times))"
    }

    func split(_ by: DataSplit, time: String?) throws -> String {
        switch by {
        case .field(let field): return "coalesce(\(engine.label(try column(field), try definition(field).kind)), 'Unknown')"
        case .group(_, let when): return "case when \(try conditions(when, time: time).joined(separator: " and ")) then 'Yes' else 'No' end"
        }
    }
}
