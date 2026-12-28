import Foundation
import NoodleCore

/// What the model said: choices, or why the data cannot answer.
public enum DataReply: Equatable, Sendable {
    case plan(DataPlan)
    case cannotAnswer(String)

    public init(text: String) throws {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text[start...end].utf8)) else {
            throw DataRefusal("reply with one JSON object and nothing else")
        }
        let reply = try Settings(value, "reply")
        guard let kind = reply.text("kind") else { throw DataRefusal("kind is numbers, retention, funnel or cannot_answer") }
        if kind == "cannot_answer" { self = .cannotAnswer(reply.text("why") ?? "") } else { self = .plan(try DataPlan(value, kind: kind)) }
    }
}

/// One JSON object of the reply. A setting in the wrong place once gave a believable wrong number, so an unknown one is refused, never ignored.
private struct Settings {
    let name: String
    let values: [String: JSONValue]

    init(_ value: JSONValue?, _ name: String, allowed: String? = nil) throws {
        guard case .object(let object) = value else { throw DataRefusal("\(name) is an object" + (allowed.map { " with: \($0)" } ?? "")) }
        self.name = name
        values = object.filter { $0.value != .null }
        guard let allowed else { return }
        let known = Set(allowed.split(separator: " ").map(String.init))
        let extra = values.filter { !known.contains($0.key) && $0.value != .array([]) && $0.value != .bool(false) }.keys.min()
        if let extra { throw DataRefusal("\(extra) is not a setting of \(name); it has: \(allowed.replacingOccurrences(of: " ", with: ", "))") }
    }

    func text(_ key: String) -> String? { values[key]?.string }
    func need(_ key: String) throws -> String {
        guard let text = text(key), !text.isEmpty else { throw DataRefusal("\(name) needs \(key)") }
        return text
    }
    func number(_ key: String) throws -> Int? {
        guard let value = values[key] else { return nil }
        guard let number = value.double, number == number.rounded(), (0...100_000).contains(number) else { throw DataRefusal("\(key) of \(name) is a whole number") }
        return Int(number)
    }
    func flag(_ key: String) -> Bool { values[key] == .bool(true) }
    func list(_ key: String) throws -> [JSONValue] {
        guard let value = values[key] else { return [] }
        guard case .array(let list) = value else { throw DataRefusal("\(key) of \(name) is a list") }
        return list
    }
    func choice<Choice: RawRepresentable>(_ key: String, _ meaning: String) throws -> Choice? where Choice.RawValue == String {
        guard let value = values[key] else { return nil }
        guard let choice = value.string.flatMap(Choice.init(rawValue:)) else { throw DataRefusal("\(key) is \(meaning)") }
        return choice
    }
    func period(_ key: String) throws -> DataPeriod? {
        guard let value = values[key] else { return nil }
        let period = try Settings(value, "period", allowed: "from to")
        let made = DataPeriod(from: try DataDay(try period.need("from")).text, to: try DataDay(try period.need("to")).text)
        guard made.from <= made.to else { throw DataRefusal("a period starts before it ends") }
        return made
    }
    func conditions(_ key: String = "where") throws -> [DataCondition] { try list(key).map(DataCondition.init) }
}

extension DataPlan {
    init(_ value: JSONValue, kind: String) throws {
        let shapes = ["numbers": "kind title measures combine per by period compare_with order limit",
                      "retention": "kind title start back from_day to_day per by period",
                      "funnel": "kind title steps within_days by period"]
        guard let known = Kind(rawValue: kind), let shape = shapes[kind] else { throw DataRefusal("kind is numbers, retention, funnel or cannot_answer") }
        let plan = try Settings(value, kind, allowed: shape)
        self.init(kind: known, title: plan.text("title") ?? "")
        measures = try plan.list("measures").map(DataMeasure.init)
        combine = try plan.choice("combine", "null, divide or percent")
        per = try plan.choice("per", "day, week, month or null")
        by = try plan.list("by").map(DataSplit.init)
        period = try plan.period("period")
        compareWith = try plan.period("compare_with")
        lowestFirst = plan.text("order") == "lowest"
        limit = try plan.number("limit")
        withinDays = try plan.number("within_days")
        steps = try plan.list("steps").map { try DataStep($0) }
        guard known == .retention else { return }
        start = try DataStep(plan.values["start"], name: "start")
        back = try DataStep(plan.values["back"], name: "back")
        guard let from = try plan.number("from_day"), let to = try plan.number("to_day"), from <= to else {
            throw DataRefusal("from_day and to_day are whole numbers of days after the start, both included")
        }
        (fromDay, toDay) = (from, to)
    }
}

extension DataMeasure {
    init(_ value: JSONValue) throws {
        let measure = try Settings(value, "measure", allowed: "name source count field where time_field any_time average_per days_from days_to latest divide_by")
        guard let count: Count = try measure.choice("count", "rows, people, sum, average, median, min or max") else { throw DataRefusal("measure needs count") }
        self.init(name: measure.text("name") ?? "", source: try measure.need("source"), count: count)
        field = measure.text("field")
        conditions = try measure.conditions()
        timeField = measure.text("time_field")
        anyTime = measure.flag("any_time")
        averagePer = try measure.choice("average_per", "day, week, month or null")
        daysFrom = measure.text("days_from")
        if let until = measure.values["days_to"] {
            if let field = until.string { daysTo = .field(field) } else {
                daysTo = .first(try DataStep(try Settings(until, "days_to", allowed: "first").values["first"], name: "first"))
            }
        }
        if let newest = measure.values["latest"] { latest = try DataStep(newest, name: "latest") }
        if let divide = measure.values["divide_by"] {
            let settings = try Settings(divide, "divide_by", allowed: "field values")
            let numbers = try Settings(settings.values["values"], "values of divide_by").values.compactMapValues(\.double)
            guard !numbers.isEmpty, numbers.values.allSatisfy({ $0 > 0 }) else { throw DataRefusal("values of divide_by are numbers above 0") }
            divideBy = DivideBy(field: try settings.need("field"), values: numbers)
        }
    }
}

extension DataStep {
    init(_ value: JSONValue?, name: String = "step") throws {
        let step = try Settings(value, name, allowed: "name source where time_field")
        self.init(name: step.text("name") ?? "", source: try step.need("source"), conditions: try step.conditions(), timeField: step.text("time_field"))
    }
}

extension DataSplit {
    init(_ value: JSONValue) throws {
        if let field = value.string { self = .field(field); return }
        let group = try Settings(value, "group", allowed: "name when")
        let when = try group.conditions("when")
        guard !when.isEmpty else { throw DataRefusal("a group needs when: a list of conditions") }
        self = .group(name: group.text("name") ?? "Group", when: when)
    }
}

extension DataCondition {
    init(_ value: JSONValue) throws {
        let op = value["op"]?.string ?? ""
        if op == "did" || op == "did_not" {
            let did = try Settings(value, "did", allowed: "op source where times within_days period")
            self = .did(Did(did: op == "did", source: try did.need("source"), conditions: try did.conditions(),
                            times: max(1, try did.number("times") ?? 1), withinDays: try did.number("within_days"), period: try did.period("period")))
            return
        }
        let condition = try Settings(value, "condition", allowed: "field op values")
        guard let known = Op(rawValue: op) else { throw DataRefusal("\(op.isEmpty ? "a condition without op" : op) is not a known op") }
        let given: [JSONValue] = switch condition.values["values"] {
        case .array(let list): list
        case .some(let one): [one]
        case nil: []
        }
        let values = given.compactMap { value -> DataValue? in
            if let text = value.string { return .text(text) }
            if case .bool(let bool) = value { return .bool(bool) }
            return value.double.map(DataValue.number)
        }
        guard !values.isEmpty || known == .isEmpty || known == .isNotEmpty else { throw DataRefusal("condition on \(condition.text("field") ?? "a field") needs values") }
        self = .field(try condition.need("field"), known, values)
    }
}

extension DataBrowse {
    init(reply text: String, table: String) throws {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text[start...end].utf8)) else { throw DataRefusal("reply with one JSON object and nothing else") }
        if let why = value["cannot"]?.string { throw DataCannot(why: why) }
        let choices = try Settings(value, "reply", allowed: "where sort")
        self.init(table: table, conditions: try choices.conditions())
        guard let sort = choices.values["sort"] else { return }
        let by = try Settings(sort, "sort", allowed: "field order"), field = DataSchema.split(try by.need("field"), in: table)
        guard field.table == table else { throw DataRefusal("sort only by a field of \(table)") }
        order = Order(column: field.column, ascending: by.text("order") == "lowest")
    }
}

/// The tables do not hold what was asked for. Asking again would not help.
struct DataCannot: Error, LocalizedError { let why: String; var errorDescription: String? { why } }
