import Foundation

/// What an answer says about itself below the picture: what the sentence above has no word for, and doubts about money.
extension DataPlan {
    func moneyNotes(_ schema: DataSchema) -> [String] {
        let mixed = measures.compactMap { currencies($0, schema) }
        var notes: [String] = []
        if mixed.contains(true) { notes.append(String(localized: "Adds up amounts in different currencies.")) } else if mixed.contains(false) { notes.append(String(localized: "May add up amounts in different currencies.")) }
        guard combine != .percent else { return notes }
        for field in Set(measures.compactMap { $0.daysTo == nil && ![.rows, .people].contains($0.count) ? $0.field : nil }).sorted() where DataSource.isMoney(field) && !field.lowercased().hasSuffix("_cents") {
            guard let column = measures.lazy.compactMap({ schema.column(field, in: $0.latest?.source ?? $0.source) }).first, column.kind == .number, column.type.lowercased().contains(/^(nullable\()?u?(small|big|medium|tiny)?int/) else { continue }
            notes.append(String(localized: "“\(DataCondition.plain(field))” is shown as it is stored. If that is in cents, the real amount is 100 times smaller."))
        }
        return notes
    }

    /// true when several currencies are known to be mixed, false when they could be, nil when they are not.
    private func currencies(_ measure: DataMeasure, _ schema: DataSchema) -> Bool? {
        guard [.sum, .average, .median].contains(measure.count), measure.daysTo == nil, let field = measure.field else { return nil }
        let table = DataSchema.split(field, in: measure.latest?.source ?? measure.source).table
        guard let currency = schema.table(table)?.columns.first(where: { $0.name.lowercased().hasPrefix("currency") && $0.kind == .text }) else { return nil }
        if currency.values?.count == 1, currency.valuesAreComplete { return nil }
        let fixed = (measure.conditions + (measure.latest?.conditions ?? [])).contains { if case .field(let field, .is, let values) = $0 { values.count == 1 && field.hasSuffix(currency.name) } else { false } }
        guard !fixed, measure.divideBy?.field.hasSuffix(currency.name) != true, !by.contains(where: { if case .field(let field) = $0 { field.hasSuffix(currency.name) } else { false } }) else { return nil }
        return (currency.values?.count ?? 0) > 1 ? true : DataSource.isMoney(field) ? false : nil
    }

    /// Every choice that changes the number and is not in the sentence.
    func details(_ schema: DataSchema, sql: String) -> [String] {
        var notes: [String] = []
        for measure in measures { notes += details(of: measure) }
        if kind == .retention {
            if let start, let field = start.timeField { notes.append(dates(field, String(localized: "The first day"))) }
            if let back { notes += details(of: back, String(localized: "Coming back")) }
        }
        if kind == .funnel {
            for (i, step) in steps.enumerated() {
                let name = step.name.isEmpty ? String(localized: "Step \(i + 1)") : step.name
                // The first step's conditions are in the sentence.
                notes += details(of: DataStep(name: step.name, source: step.source, conditions: i == 0 ? [] : step.conditions, timeField: step.timeField), name)
            }
            if let days = withinDays, days > 0 { notes.append(String(localized: "All steps within \(days) days of the first.")) }
        }
        for case .group(let name, let when) in by { notes.append(String(localized: "“\(name)” means \(Self.list(when)).")) }
        if per == nil, let limit, limit > 0, !by.isEmpty { notes.append(lowestFirst ? String(localized: "Shows the lowest \(limit).") : String(localized: "Shows the highest \(limit).")) }
        // Who bought or who typed it in: say which was meant.
        for source in Set(measures.map(\.source) + [start?.source, back?.source].compactMap { $0 } + steps.map(\.source)).sorted() {
            for parent in schema.table(source)?.parents ?? [] where parent.isOneOfSeveral && (countsPeople && sql.contains(".\(schema.engine.name(parent.column))") || Self.joins(schema.engine.name(parent.column), sql)) {
                notes.append(String(localized: "\(DataCondition.plain(parent.table).capitalizedFirst) are taken from “\(DataCondition.plain(parent.column))” in \(DataCondition.plain(source))."))
            }
        }
        var seen: Set<String> = []
        return notes.filter { seen.insert($0).inserted }
    }

    private var countsPeople: Bool { kind != .numbers || measures.contains { $0.count == .people } }
    /// Whether the SQL joins by this column: `= a."user_id"`. The name itself may have spaces.
    static func joins(_ column: String, _ sql: String) -> Bool {
        func isName(_ letter: Character) -> Bool { letter.isLetter || letter.isNumber || letter == "_" }
        return sql.split(separator: " = ").dropFirst().contains { piece in
            let rest = piece.drop { isName($0) || $0 == "(" }
            return rest.hasPrefix(".\(column)") && rest.dropFirst(column.count + 1).first.map(isName) != true
        }
    }

    private func details(of measure: DataMeasure) -> [String] {
        let name = measure.name.isEmpty ? String(localized: "The number") : "“\(measure.name)”"
        var notes: [String] = []
        if let from = measure.daysFrom, let until = measure.daysTo {
            let end = switch until {
            case .field(let field): DataCondition.plain(field)
            case .first(let step): String(localized: "the first \(Self.described(step))")
            }
            notes.append(Self.said(name, measure.count, String(localized: "the days from \(DataCondition.plain(from)) to \(end)")))
        } else if let field = measure.field, ![.rows, .people].contains(measure.count) {
            // Cents are shown as whole money.
            let plain = DataCondition.plain(field), what = plain.lowercased().hasSuffix(" cents") ? String(plain.dropLast(6)) : plain
            notes.append(Self.said(name, measure.count, "“\(what)”"))
        }
        if let latest = measure.latest { notes.append(String(localized: "Only the newest of \(Self.described(latest)) is used.")) }
        if let divide = measure.divideBy {
            let parts = divide.values.sorted { $0.key < $1.key }.map { "\($0.key) ÷ \(DataValue.number($0.value).text)" }.joined(separator: ", ")
            notes.append(String(localized: "Divided by \(DataCondition.plain(divide.field)): \(parts)."))
        }
        if let per = measure.averagePer {
            notes.append(per == .day ? String(localized: "\(name) is an average per day.") : per == .week ? String(localized: "\(name) is an average per week.") : String(localized: "\(name) is an average per month."))
        }
        if measure.anyTime, period != nil { notes.append(String(localized: "\(name) counts all time, not only these days.")) }
        if let field = measure.timeField { notes.append(dates(field, name)) }
        // The sentence lists the conditions of all numbers together; say it when they are not the same.
        let own = measure.conditions.filter { condition in measures.contains { !$0.conditions.contains(condition) } }
        if combine != .percent, !own.isEmpty { notes.append(String(localized: "\(name) counts only \(Self.list(own)).")) }
        return notes
    }

    private func details(of step: DataStep, _ name: String) -> [String] {
        (step.conditions.isEmpty ? [] : [String(localized: "“\(name)” counts only \(Self.described(step)).")]) + (step.timeField.map { [dates($0, "“\(name)”")] } ?? [])
    }
    private func dates(_ field: String, _ name: String) -> String { String(localized: "\(name) goes by “\(DataCondition.plain(field))”.") }
    private static func said(_ name: String, _ count: DataMeasure.Count, _ what: String) -> String {
        switch count {
        case .average: String(localized: "\(name) is the average of \(what).")
        case .median: String(localized: "\(name) is the median of \(what).")
        case .min: String(localized: "\(name) is the lowest of \(what).")
        case .max: String(localized: "\(name) is the highest of \(what).")
        case .rows, .people, .sum: String(localized: "\(name) adds up \(what).")
        }
    }
    private static func list(_ conditions: [DataCondition]) -> String { conditions.map(\.summary).formatted(.list(type: .and)) }
    private static func described(_ step: DataStep) -> String {
        DataCondition.plain(step.source) + (step.conditions.isEmpty ? "" : String(localized: " where \(list(step.conditions))"))
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
