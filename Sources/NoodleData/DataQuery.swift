import Foundation

/// The SQL for a set of choices, and what each of its columns is.
public struct DataQuery: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case group, span(DataPlan.Span), count, number, money(String?), percent, change, days }
        public var title: String
        public var kind: Kind
        public init(title: String, kind: Kind) { self.title = title; self.kind = kind }
        public var isGroup: Bool {
            switch kind {
            case .group, .span: true
            default: false
            }
        }
    }
    public var sql: String
    public var columns: [Column]

    public init(_ plan: DataPlan, schema: DataSchema, clock: DataClock) throws {
        let writer = DataWriter(plan: plan, schema: schema, clock: clock)
        self = switch plan.kind {
        case .numbers: try writer.numbers()
        case .retention: try writer.retention()
        case .funnel: try writer.funnel()
        }
    }

    init(_ columns: [(title: String, kind: Column.Kind, sql: String)], rest: String) {
        self.columns = columns.map { Column(title: $0.title, kind: $0.kind) }
        sql = "select " + columns.enumerated().map { "\($1.sql) as c\($0)" }.joined(separator: ", ") + rest
    }
}

struct DataWriter {
    let plan: DataPlan
    let schema: DataSchema
    let clock: DataClock
    var engine: DataEngine { schema.engine }
    typealias Output = (title: String, kind: DataQuery.Column.Kind, sql: String)

    var dimensions: [(title: String, kind: DataQuery.Column.Kind)] {
        (plan.per.map { [($0.rawValue, .span($0))] } ?? []) + plan.by.map { ($0.label, .group) }
    }
    func dimensionSQL(_ source: DataSource, time: String?) throws -> [String] {
        var list: [String] = []
        if let per = plan.per {
            guard let time else { throw DataRefusal("\(source.table.name) has no time, so it cannot be shown by \(per.rawValue)") }
            list.append(engine.start(of: per, time))
        }
        return try list + plan.by.map { try source.split($0, time: time) }
    }
    func clause(_ conditions: [String]) -> String { conditions.isEmpty ? engine.always : conditions.joined(separator: " and ") }
    static func positions(_ count: Int) -> String { (1...max(1, count)).map(String.init).joined(separator: ", ") }

    // MARK: Numbers

    func numbers() throws -> DataQuery {
        let measures = plan.measures
        guard (1...4).contains(measures.count) else { throw DataRefusal("give one to four measures") }
        guard plan.combine == nil || measures.count == 2 else { throw DataRefusal("combine needs exactly two measures: the part, then the whole") }
        guard plan.compareWith == nil || plan.period != nil else { throw DataRefusal("compare_with needs a period") }
        let keys = dimensions.indices.map { "d\($0)" }
        let names = titles()
        let groups: [Output] = zip(dimensions, keys).map { ($0.title, $0.kind, $1) }
        let (joined, values) = try block(plan.period, tag: "a", keys: keys)
        var columns = groups
        var from = " from \(joined)"
        if let before = plan.compareWith {
            let (old, oldValues) = try block(before, tag: "b", keys: keys)
            for (i, name) in names.enumerated() {
                columns += [(name.title, name.kind, "v\(i)"), (String(localized: "\(name.title) before"), name.kind, "o\(i)"),
                            (String(localized: "Change"), .change, "\(engine.hundred) * (v\(i) - o\(i)) / nullif(o\(i), 0)")]
            }
            let now = "select \((keys + values.enumerated().map { "\($1) v\($0)" } + values.indices.map { "\(engine.noNumber) o\($0)" }).joined(separator: ", ")) from \(joined)"
            let then = "select \((keys + values.indices.map { "\(engine.noNumber) v\($0)" } + oldValues.enumerated().map { "\($1) o\($0)" }).joined(separator: ", ")) from \(old)"
            from = " from " + merged([now, then], keys: keys, values: values.indices.map { "v\($0)" } + values.indices.map { "o\($0)" }, as: "compared")
        } else {
            columns += zip(names, values).map { ($0.title, $0.kind, $1) }
        }
        if !keys.isEmpty {
            let rest = keys.indices.map { String($0 + 1) }.joined(separator: ", ")
            let way = plan.lowestFirst ? "asc" : "desc"
            // SQL Server sorts by a column's place, but only works something out from its whole text.
            let order = engine != .sqlserver ? engine.lastWhenEmpty(keys.count, way) : (plan.lowestFirst ? "case when \(columns[keys.count].sql) is null then 1 else 0 end, " : "") + "\(keys.count + 1) \(way)"
            from += " order by " + (plan.per != nil ? rest : order + ", \(rest)")
        }
        // Over time a limit would cut weeks, not groups. The picture shows the biggest groups itself.
        if plan.per == nil, let limit = plan.limit, limit > 0 { from += engine.page(limit, isOrdered: !keys.isEmpty) }
        return DataQuery(columns, rest: from)
    }

    /// Answers with the same groups side by side. A group one of them lacks stays, which MySQL has no join for.
    private func merged(_ parts: [String], keys: [String], values: [String], as name: String) -> String {
        let head = (keys + values.map { "max(\($0)) \($0)" }).joined(separator: ", ")
        return "(select \(head) from (\(parts.joined(separator: " union all "))) \(name)_all\(keys.isEmpty ? "" : " group by \(keys.joined(separator: ", "))")) \(name)"
    }

    private func on(_ keys: [String], _ other: String) -> String {
        if keys.isEmpty { return "on \(engine.always)" }
        return engine == .sqlserver ? "on " + keys.map { "c0.\($0) = \(other).\($0)" }.joined(separator: " and ") : "using (\(keys.joined(separator: ", ")))"
    }

    func titles() -> [(title: String, kind: DataQuery.Column.Kind)] {
        guard let combine = plan.combine else {
            return plan.measures.enumerated().map { ($1.name.isEmpty ? String(localized: "Value \($0 + 1)") : $1.name, kind($1)) }
        }
        let name = plan.measures.map(\.name).filter { !$0.isEmpty }.joined(separator: " / ")
        if combine == .percent { return [(name, .percent)] }
        if case .money(let currency) = kind(plan.measures[0]), kind(plan.measures[1]) == .count { return [(name, .money(currency))] }
        return [(name, .number)]
    }

    private func kind(_ measure: DataMeasure) -> DataQuery.Column.Kind {
        if measure.count == .rows || measure.count == .people { return measure.averagePer == nil ? .count : .number }
        if measure.daysTo != nil { return .days }
        guard let field = measure.field?.lowercased() else { return .number }
        let owner = schema.table(DataSchema.split(field, in: measure.latest?.source ?? measure.source).table)
        let currency = owner?.columns.first { $0.name.lowercased().hasPrefix("currency") }
        guard DataSource.isMoney(field) else { return .number }
        return .money(currency?.values?.count == 1 && currency?.valuesAreComplete == true ? currency?.values?.first?.uppercased() : nil)
    }

    private func block(_ period: DataPeriod?, tag: String, keys: [String]) throws -> (from: String, values: [String]) {
        let parts = try plan.measures.enumerated().map { try measure($1, period: period, alias: "\(tag)\($0)", keys: keys) }
        let from = parts.count == 1 ? "(\(parts[0])) \(tag)" : merged(parts.enumerated().map { i, part in
            "select \((keys + parts.indices.map { $0 == i ? "v v\($0)" : "\(engine.noNumber) v\($0)" }).joined(separator: ", ")) from (\(part)) \(tag)_\(i)"
        }, keys: keys, values: parts.indices.map { "v\($0)" }, as: tag)
        let values = plan.measures.enumerated().map { i, measure in
            let value = parts.count == 1 ? "v" : "v\(i)"
            return [.rows, .people, .sum].contains(measure.count) ? "coalesce(\(value), 0)" : value
        }
        guard let combine = plan.combine else { return (from, values) }
        return (from, ["\(combine == .percent ? engine.hundred : engine.one) * \(values[0]) / nullif(\(values[1]), 0)"])
    }

    private func measure(_ measure: DataMeasure, period: DataPeriod?, alias: String, keys: [String]) throws -> String {
        let source = try DataSource(schema, measure.source, alias, clock.zone)
        let time = measure.timeField == nil && source.table.time == nil ? nil : try source.time(measure.timeField)
        let dimensions = try dimensionSQL(source, time: time)
        var conditions = try source.conditions(measure.conditions, time: time)
        var period = measure.anyTime ? nil : period
        if measure.averagePer != nil, let asked = period {
            guard plan.per == nil else { throw DataRefusal("average_per gives one number for the whole period, so it has no per: leave out one of the two") }
            // Days still to come do not count, on either side of the division.
            period = DataPeriod(from: asked.from, to: try max(DataDay(asked.from), min(DataDay(asked.to), clock.today.adding(-1))).text)
        }
        if let period { conditions.append(try source.between(measure.timeField, period)) } else if plan.per != nil || measure.timeField != nil, let time {
            conditions.append("\(time) is not null")
        }
        let head = zip(dimensions, keys).map { "\($0) \($1)" }
        if engine == .sqlserver {
            let steps = try measure.averagePer.map { bucket in
                guard let period, let time else { throw DataRefusal("average_per needs a period") }
                return (start: engine.start(of: bucket, time), count: max(1, bucket.count(from: try DataDay(period.from), to: try DataDay(period.to))))
            }
            return try serverMeasure(measure, source, head: head, keys: keys, conditions: conditions, steps: steps)
        }
        let grouped = keys.isEmpty ? "" : " group by \(keys.joined(separator: ", "))"
        if measure.count == .median, engine.median("") == nil {
            // The middle row, or the two around the middle.
            guard measure.averagePer == nil else { throw DataRefusal("average_per does not go with a median") }
            let number = try number(measure, source)
            let over = keys.isEmpty ? "" : "partition by \(keys.joined(separator: ", "))"
            let picked = "select \((head + ["\(number) x"]).joined(separator: ", ")) from \(source.sql) where \(clause(conditions))"
            let ranked = "select \((keys + ["x", "row_number() over (\(over) order by x is null, x) place", "count(x) over (\(over)) total"]).joined(separator: ", ")) from (\(picked)) picked"
            return "select \((keys + ["avg(case when 2 * place between total and total + 2 then \(engine.one) * x end) v"]).joined(separator: ", ")) from (\(ranked)) ranked\(grouped)"
        }
        let value = try value(measure, source)
        guard let bucket = measure.averagePer else {
            return "select \((head + ["\(value) v"]).joined(separator: ", ")) from \(source.sql) where \(clause(conditions))"
                + (keys.isEmpty ? "" : " group by \(Self.positions(keys.count))")
        }
        guard let period, let time else { throw DataRefusal("average_per needs a period") }
        // Days without anyone count as zero.
        let steps = max(1, bucket.count(from: try DataDay(period.from), to: try DataDay(period.to)))
        let inside = (["\(engine.start(of: bucket, time)) bucket"] + head + ["\(value) w"]).joined(separator: ", ")
        return "select \((keys + ["\(engine.one) * sum(w) / \(steps) v"]).joined(separator: ", ")) from (select \(inside) from \(source.sql) where \(clause(conditions))"
            + " group by \(Self.positions(keys.count + 1))) buckets\(grouped)"
    }

    private func value(_ measure: DataMeasure, _ source: DataSource) throws -> String {
        switch measure.count {
        case .rows: return "count(*)"
        case .people: return "count(distinct \(try source.person()))"
        case .sum, .average, .median, .min, .max: break
        }
        let number = try number(measure, source)
        return switch measure.count {
        case .median: engine.median(number) ?? "null"
        case .average: "avg(\(engine == .mysql ? "\(engine.one) * (\(number))" : number))"
        default: "\(measure.count.rawValue)(\(number))"
        }
    }

    func number(_ measure: DataMeasure, _ source: DataSource) throws -> String {
        var number: String
        if let from = measure.daysFrom, let until = measure.daysTo {
            let end: String = switch until {
            case .field(let field): try source.instant(field)
            case .first(let step): try firstTime(step, after: try source.instant(from), source)
            }
            number = engine.days(from: try source.instant(from), to: end)
        } else if let newest = measure.latest {
            number = try latest(newest, measure.field, source)
        } else {
            guard let field = measure.field else { throw DataRefusal("\(measure.count.rawValue) needs a field, or days_from and days_to") }
            number = try source.number(field)
        }
        if let divide = measure.divideBy {
            let known = try source.definition(divide.field)
            if known.valuesAreComplete, let all = known.values, let wrong = divide.values.keys.sorted().first(where: { !all.contains($0) }) {
                throw source.invalidValue(wrong, for: divide.field, column: known)
            }
            let cases = divide.values.sorted { $0.key < $1.key }.map { "when \(engine.text($0.key)) then \($0.value)" }.joined(separator: " ")
            // Two whole numbers would lose what is after the point: 79 / 12 is 6.
            number = "\(engine.one) * (\(number)) / case \(engine.label(try source.column(divide.field), known.kind)) \(cases) else 1 end"
        }
        return number
    }

    /// When this row's person first did something, such as their first payment.
    private func firstTime(_ step: DataStep, after start: String, _ source: DataSource) throws -> String {
        let other = try DataSource(schema, step.source, "\(source.alias)f", clock.zone)
        let time = try other.instant(step.timeField)
        var conditions = try other.conditions(step.conditions, time: try other.time(step.timeField))
        if engine == .clickhouse {
            let whose = try other.person()
            conditions += ["\(whose) is not null", "\(time) is not null"]
            let found = source.lookUp("select \(whose) p, groupArray(assumeNotNull(\(time))) ts from \(other.sql) where \(clause(conditions)) group by p", on: try source.person())
            let later = "arrayFilter(t -> t >= \(start), \(found).ts)"
            return "if(empty(\(later)), null, arrayMin(\(later)))"
        }
        conditions += ["\(try other.person()) = \(try source.person())", "\(time) >= \(start)"]
        return "(select min(\(time)) from \(other.sql) where \(clause(conditions)))"
    }

    /// The newest matching row's number for each row: what a subscription last paid.
    private func latest(_ step: DataStep, _ field: String?, _ source: DataSource) throws -> String {
        let other = try DataSource(schema, step.source, "\(source.alias)l", clock.zone)
        guard let link = other.table.parent(source.table.name) else { throw DataRefusal("\(other.table.name) rows do not point to \(source.table.name)") }
        guard let field else { throw DataRefusal("latest needs field: the number to take from the newest row") }
        let (number, time) = (try other.number(field), try other.time(step.timeField))
        let (theirs, own) = ("\(other.alias).\(engine.name(link.column))", "\(source.alias).\(engine.name(link.key))")
        if engine == .clickhouse {
            let conditions = try other.conditions(step.conditions, time: time) + ["\(theirs) is not null"]
            // As a pair, because a newest row without a number must not give way to an older one that has it.
            let found = source.lookUp("select \(theirs) p, argMax(tuple(toNullable(\(number))), \(time)) newest from \(other.sql) where \(clause(conditions)) group by p", on: own)
            return "\(found).newest.1"
        }
        let conditions = try other.conditions(step.conditions, time: time) + ["\(theirs) = \(own)"]
        return "(select \(engine.top(1))\(number) from \(other.sql) where \(clause(conditions)) order by \(time) desc\(engine.limit(1)))"
    }

    // MARK: Retention and funnels

    func retention() throws -> DataQuery {
        guard let start = plan.start, let back = plan.back else { throw DataRefusal("retention needs start and back") }
        let source = try DataSource(schema, start.source, "s", clock.zone), returning = try DataSource(schema, back.source, "r", clock.zone)
        let time = try source.time(start.timeField), person = try source.person()
        var conditions = try source.conditions(start.conditions, time: time) + ["\(person) is not null"]
        if let period = plan.period { conditions.append(try source.between(start.timeField, period)) }
        let cohort = perPerson(try dimensionSQL(source, time: time), person, time, as: ["t0"], source, conditions)
        let seen = try returning.time(back.timeField)
        let whose = try returning.person(), edges = (engine.adding(plan.fromDay, to: "c.t0"), engine.adding(plan.toDay + 1, to: "c.t0"))
        var came = try returning.conditions(back.conditions, time: seen), returned: String, found = ""
        if engine == .clickhouse {
            came += ["\(whose) is not null", "\(seen) is not null"]
            found = " left join (select \(whose) p, groupArray(assumeNotNull(\(seen))) ts from \(returning.sql) where \(clause(came)) group by p) b on b.p = c.person"
            returned = "countIf(arrayExists(t -> t >= \(edges.0) and t < \(edges.1), b.ts))"
        } else {
            came += ["\(whose) = c.person", "\(seen) >= \(edges.0)", "\(seen) < \(edges.1)"]
            returned = "count(case when exists (select 1 from \(returning.sql) where \(clause(came))) then 1 end)"
        }
        let groups: [Output] = dimensions.enumerated().map { ($1.title, $1.kind, "d\($0)") }
        var people = "(\(cohort)) c\(found) where \(engine.adding(plan.toDay + 1, to: "c.t0")) <= \(engine.midnight(clock.today.text, clock.zone))"
        if engine == .sqlserver {
            // It does not count what a question inside the count finds, so each person is asked about first.
            people = "(select c.*, case when exists (select 1 from \(returning.sql) where \(clause(came))) then 1 else 0 end came from \(people)) c"
            returned = "count(case when came = 1 then 1 end)"
        }
        let order = groups.isEmpty ? "" : " group by \(engine == .sqlserver ? groups.map(\.sql).joined(separator: ", ") : Self.positions(groups.count)) order by \(Self.positions(groups.count))"
        return DataQuery(groups + [(String(localized: "People"), .count, "count(*)"), (String(localized: "Came back"), .count, returned),
                                   (String(localized: "Came back %"), .percent, "\(engine.hundred) * \(returned) / nullif(count(*), 0)")],
                         rest: " from \(people)\(order)")
    }

    /// One row for each person: their groups, and when they first did it.
    private func perPerson(_ groups: [String], _ person: String, _ time: String, as names: [String], _ source: DataSource, _ conditions: [String]) -> String {
        let rest = " from \(source.sql) where \(clause(conditions))"
        guard engine == .sqlserver else {
            return "select \((groups.enumerated().map { "min(\($1)) d\($0)" } + ["\(person) person"] + names.map { "min(\(time)) \($0)" }).joined(separator: ", "))\(rest) group by \(person)"
        }
        // It takes no smallest of what a question inside finds, so that is found first.
        let found = "select \((groups.enumerated().map { "\($1) d\($0)" } + ["\(person) person", "\(time) t"]).joined(separator: ", "))\(rest)"
        return "select \((groups.indices.map { "min(d\($0)) d\($0)" } + ["person"] + names.map { "min(t) \($0)" }).joined(separator: ", ")) from (\(found)) started group by person"
    }

    func funnel() throws -> DataQuery {
        guard (2...8).contains(plan.steps.count) else { throw DataRefusal("a funnel needs two to eight steps") }
        guard plan.per == nil else { throw DataRefusal("a funnel has no per") }
        let keys = plan.by.indices.map { "d\($0)" }
        var with: [String] = []
        for (i, step) in plan.steps.enumerated() {
            let source = try DataSource(schema, step.source, "f\(i)", clock.zone)
            let time = try source.time(step.timeField), person = try source.person()
            var conditions = try source.conditions(step.conditions, time: time)
            if i == 0 {
                conditions.append("\(person) is not null")
                if let period = plan.period { conditions.append(try source.between(step.timeField, period)) }
                let head = try plan.by.map { try source.split($0, time: time) }
                with.append("s0 as (\(perPerson(head, person, time, as: ["t0", "t"], source, conditions)))")
            } else {
                conditions += ["\(person) = p.person", "\(time) >= p.t"]
                if let days = plan.withinDays, days > 0 { conditions.append("\(time) < \(engine.adding(days, to: "p.t0"))") }
                let kept = keys.map { "p.\($0)" } + ["p.person", "p.t0"]
                with.append("s\(i) as (select \((kept.map { "\($0) \($0.dropFirst(2))" } + ["min(\(time)) t"]).joined(separator: ", ")) from s\(i - 1) p join \(source.sql) on \(engine.always)"
                    + " where \(clause(conditions)) group by \(kept.joined(separator: ", ")))")
            }
        }
        let group = keys.isEmpty ? "" : " group by \(keys.joined(separator: ", "))"
        let counts = plan.steps.indices.map { "(select \((keys + ["count(*) n\($0)"]).joined(separator: ", ")) from s\($0)\(group)) c\($0)" }
        let last = plan.steps.count - 1
        var columns: [Output] = zip(plan.by, keys).map { ($0.label, .group, engine == .sqlserver ? "c0.\($1)" : $1) }
        columns += plan.steps.enumerated().map { ($1.name.isEmpty ? String(localized: "Step \($0 + 1)") : $1.name, .count, "coalesce(n\($0), 0)") }
        columns.append((String(localized: "Overall"), .percent, "\(engine.hundred) * coalesce(n\(last), 0) / nullif(n0, 0)"))
        var query = DataQuery(columns, rest: " from \(counts[0])" + counts.enumerated().dropFirst().map { " left join \($1) \(on(keys, "c\($0)"))" }.joined()
            + (keys.isEmpty ? "" : " order by \(Self.positions(keys.count))"))
        query.sql = "with \(with.joined(separator: ", ")) " + query.sql
        return query
    }
}
