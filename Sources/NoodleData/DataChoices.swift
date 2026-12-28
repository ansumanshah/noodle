import Foundation

/// The periods a person picks from a menu.
public enum DataPeriodChoice: String, CaseIterable, Identifiable, Sendable {
    case last7, last30, last90, thisMonth, lastMonth, thisYear, all
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .last7: String(localized: "Last 7 days")
        case .last30: String(localized: "Last 30 days")
        case .last90: String(localized: "Last 90 days")
        case .thisMonth: String(localized: "This month")
        case .lastMonth: String(localized: "Last month")
        case .thisYear: String(localized: "This year")
        case .all: String(localized: "All time")
        }
    }

    /// Ends yesterday, as today is not over. nil is all time.
    public func period(_ clock: DataClock) -> DataPeriod? {
        let yesterday = clock.today.adding(-1)
        func from(_ day: DataDay) -> DataPeriod { DataPeriod(from: min(day, yesterday).text, to: yesterday.text) }
        switch self {
        case .last7: return from(clock.today.adding(-7))
        case .last30: return from(clock.today.adding(-30))
        case .last90: return from(clock.today.adding(-90))
        // On the first of the month and of the year there is only today.
        case .thisMonth:
            let first = clock.today.start(of: .month)
            return first > yesterday ? DataPeriod(from: first.text, to: first.text) : from(first)
        case .lastMonth:
            let last = clock.today.start(of: .month).adding(-1)
            return DataPeriod(from: last.start(of: .month).text, to: last.text)
        case .thisYear:
            guard let first = try? DataDay(clock.today.text.prefix(4) + "-01-01") else { return nil }
            return first > yesterday ? DataPeriod(from: first.text, to: first.text) : from(first)
        case .all: return nil
        }
    }

    public static func of(_ period: DataPeriod?, _ clock: DataClock) -> DataPeriodChoice? { allCases.first { $0.period(clock) == period } }
}

extension DataPeriod {
    /// The same stretch before this one: the same days of the month before, the whole month before, or as many days just before.
    public var before: DataPeriod? {
        guard let first = try? DataDay(from), let last = try? DataDay(to) else { return nil }
        if first == first.start(of: .month), last <= first.end(of: .month) {
            let old = first.adding(months: -1)
            let end = last == first.end(of: .month) ? old.end(of: .month) : min(old.adding(first.days(to: last)), old.end(of: .month))
            return DataPeriod(from: old.text, to: end.text)
        }
        let days = first.days(to: last) + 1
        return DataPeriod(from: first.adding(-days).text, to: first.adding(-1).text)
    }
}

/// Changes a person makes with a click. None of them needs the model.
extension DataPlan {
    public var canCompare: Bool { kind == .numbers && period != nil }
    public var canUseSpans: Bool { kind != .funnel && measures.allSatisfy { $0.averagePer == nil } }

    public mutating func setPeriod(_ new: DataPeriod?) {
        period = new
        if compareWith != nil { compareWith = new?.before }
    }

    public mutating func compare(with other: DataPeriod?) {
        compareWith = other
        if other != nil { per = nil }
    }
    public mutating func setSpan(_ span: Span?) {
        per = span
        if span != nil { compareWith = nil }
    }

    /// One group of a ranking, over time. nil when that group cannot be looked at alone.
    public func only(_ value: String, schema: DataSchema, clock: DataClock) -> DataPlan? {
        guard by.count == 1, case .field(let field) = by[0], let column = schema.column(field), column.kind == .text || column.kind == .bool else { return nil }
        // Rows without a value are shown as Unknown, which is not something to look for.
        guard column.kind == .bool ? ["true", "false"].contains(value) : value != "Unknown" || column.values?.contains(value) == true else { return nil }
        var plan = self
        plan.add(field: field, is: [column.kind == .bool ? .bool(value == "true") : .text(value)], schema: schema)
        (plan.by, plan.limit, plan.title) = ([], nil, "\(title): \(value)")
        if compareWith == nil {
            var over = plan
            over.per = .week
            if (try? DataQuery(over, schema: schema, clock: clock)) != nil { return over }
        }
        return (try? DataQuery(plan, schema: schema, clock: clock)) != nil ? plan : nil
    }

    /// Counting people or every row, when that is the whole question.
    public var counts: DataMeasure.Count? {
        get { kind == .numbers && measures.count == 1 && [.rows, .people].contains(measures[0].count) ? measures[0].count : nil }
        set { if let newValue, counts != nil { measures[0].count = newValue } }
    }

    /// What it is called after a change, when Claude's title no longer fits.
    public var plainTitle: String {
        guard kind == .numbers, combine == nil else { return title }
        let names = measures.map(\.name).filter { !$0.isEmpty }
        guard !names.isEmpty else { return title }
        let splits = (per.map { [$0 == .day ? String(localized: "day") : $0 == .week ? String(localized: "week") : String(localized: "month")] } ?? []) + by.map(\.label)
        let what = names.formatted(.list(type: .and))
        return splits.isEmpty ? what : String(localized: "\(what) by \(splits.formatted(.list(type: .and)))")
    }

    /// Of a share, what only the counted part must meet. Taking it away would make every share 100%.
    public var partOnly: [DataCondition] {
        guard combine != nil, measures.count == 2 else { return [] }
        return measures[0].conditions.filter { !measures[1].conditions.contains($0) }
    }

    /// Every condition in use, once each, that can be taken away.
    public var filters: [DataCondition] {
        var seen: [DataCondition] = []
        for condition in measures.flatMap(\.conditions) + (start?.conditions ?? []) + (steps.first?.conditions ?? []) where !seen.contains(condition) { seen.append(condition) }
        let part = partOnly
        return seen.filter { !part.contains($0) }
    }
    public mutating func remove(_ filter: DataCondition) { edit { $0.removeAll { $0 == filter } } }

    /// Adds a filter wherever that field can be used. Taking the same field again replaces it.
    public mutating func add(field: String, is values: [DataValue], schema: DataSchema) {
        let table = DataSchema.split(field, in: "").table
        edit(where: { source in source == table || schema.table(source)?.parent(table) != nil }, { list in
            list.removeAll { if case .field(field, .is, _) = $0 { true } else { false } }
            list.append(.field(field, .is, values))
        })
    }

    private mutating func edit(where fits: (String) -> Bool = { _ in true }, _ change: (inout [DataCondition]) -> Void) {
        for i in measures.indices where fits(measures[i].source) { change(&measures[i].conditions) }
        if let source = start?.source, fits(source) { start.map { var step = $0; change(&step.conditions); start = step } }
        if let first = steps.first, fits(first.source) { change(&steps[0].conditions) }
    }

    /// Fields with a few known values that every part of this question can reach.
    public func usableFields(_ schema: DataSchema) -> [String] {
        let sources = kind == .numbers ? measures.map(\.source) : [start?.source ?? steps.first?.source].compactMap { $0 }
        let reach = sources.map { source in Set([source] + (schema.table(source)?.parents.map(\.table) ?? [])) }
        guard let first = reach.first else { return [] }
        let shared = reach.dropFirst().reduce(first) { $0.intersection($1) }
        return schema.tables.filter { shared.contains($0.name) }.flatMap { table in
            table.columns.filter { ($0.values?.count ?? 0) > 1 || $0.kind == .bool }.map { "\(table.name).\($0.name)" }
        }
    }
}

extension DataCondition {
    static func plain(_ field: String) -> String {
        let name = field.split(separator: ".").last.map(String.init) ?? field
        return (name.hasPrefix("is_") ? String(name.dropFirst(3)) : name).replacingOccurrences(of: "_", with: " ")
    }

    /// As it reads in a sentence: "country is IN", "not staff", "no payments (status is succeeded)".
    public var summary: String {
        switch self {
        case .field(let field, let op, let values):
            let name = Self.plain(field)
            let list = values.map { value in if case .bool(let yes) = value { yes ? String(localized: "yes") : String(localized: "no") } else { value.text } }.joined(separator: ", ")
            return switch op {
            case .is where values == [.bool(true)]: name
            case .is where values == [.bool(false)]: String(localized: "not \(name)")
            case .is: String(localized: "\(name) is \(list)")
            case .isNot: String(localized: "\(name) is not \(list)")
            case .moreThan: "\(name) > \(list)"
            case .lessThan: "\(name) < \(list)"
            case .atLeast: "\(name) ≥ \(list)"
            case .atMost: "\(name) ≤ \(list)"
            case .isEmpty: String(localized: "no \(name)")
            case .isNotEmpty: String(localized: "has \(name)")
            }
        case .did(let did):
            let what = Self.plain(did.source) + (did.conditions.isEmpty ? "" : " (\(did.conditions.map(\.summary).joined(separator: ", ")))")
            var text = did.did ? (did.times > 1 ? String(localized: "\(did.times)+ \(what)") : String(localized: "has \(what)")) : String(localized: "no \(what)")
            if let days = did.withinDays, days > 0 { text += String(localized: " within \(days) days") }
            if let period = did.period { text += String(localized: " from \(period.from) to \(period.to)") }
            return text
        }
    }
}

extension DataSchema {
    /// A few questions ready to open, built from the tables alone.
    public func starters(_ clock: DataClock) -> [DataPlan] {
        guard let people, let table = table(people) else { return [] }
        let noun = table.relation.replacingOccurrences(of: "_", with: " ").lowercased()
        var made: [DataPlan] = []
        if table.time != nil {
            var plan = DataPlan(kind: .numbers, title: String(localized: "New \(noun) by week"))
            plan.measures = [DataMeasure(name: String(localized: "New \(noun)"), source: people, count: .rows)]
            // Twelve full weeks and the one that is running.
            (plan.per, plan.period) = (.week, DataPeriod(from: clock.today.adding(-84).start(of: .week).text, to: clock.today.adding(-1).text))
            made.append(plan)
        }
        if let busiest = tables.filter({ $0.time != nil && $0.parent(people) != nil }).max(by: { $0.rows < $1.rows }) {
            var plan = DataPlan(kind: .numbers, title: ["events", "sessions", "activity", "activities", "logs", "visits"].contains(busiest.relation.lowercased())
                ? String(localized: "Active people each day") : String(localized: "People with \(busiest.relation.replacingOccurrences(of: "_", with: " ")) each day"))
            plan.measures = [DataMeasure(name: String(localized: "People"), source: busiest.name, count: .people)]
            (plan.per, plan.period) = (.day, DataPeriodChoice.last30.period(clock))
            made.append(plan)
        }
        if let field = table.columns.first(where: { ($0.values?.count ?? 0) > 1 }) {
            var plan = DataPlan(kind: .numbers, title: String(localized: "\(noun.capitalized) by \(field.name.replacingOccurrences(of: "_", with: " "))"))
            plan.measures = [DataMeasure(name: noun.capitalized, source: people, count: .rows)]
            plan.by = [.field("\(people).\(field.name)")]
            made.append(plan)
        }
        return made
    }

    /// Questions a person could ask next, in the words of their own tables.
    public var suggestions: [String] {
        guard let people, let table = table(people) else { return [] }
        let noun = table.relation.replacingOccurrences(of: "_", with: " ").lowercased()
        var made: [String] = []
        if table.time != nil { made.append(String(localized: "Are there more new \(noun) than last month?")) }
        if let money = tables.first(where: { $0.columns.contains { column in ["amount", "price", "revenue"].contains { column.name.lowercased().contains($0) } } }) {
            made.append(String(localized: "How much came in from \(money.relation.replacingOccurrences(of: "_", with: " ")) each month?"))
        }
        if tables.contains(where: { $0.time != nil && $0.parent(people) != nil }) { made.append(String(localized: "How many \(noun) come back a month after joining?")) }
        return made
    }
}
