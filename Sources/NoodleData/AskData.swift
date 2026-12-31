import Foundation
import NoodleCore

/// A question's answer: the choices, the numbers and what to know about them.
public struct DataAnswer: Equatable, Sendable {
    public var plan: DataPlan
    public var query: DataQuery
    public var rows: [[JSONValue]]
    public var notes: [String]
    /// More rows were there than fit, so nothing may be said about the whole.
    public var isCut = false
    public init(plan: DataPlan, query: DataQuery, rows: [[JSONValue]], notes: [String]) { self.plan = plan; self.query = query; self.rows = rows; self.notes = notes }
}

public enum DataOutcome: Equatable, Sendable {
    case answer(DataAnswer)
    case cannotAnswer(String)
}

/// Asks the model for choices once, then works without it.
public struct AskData: Sendable {
    public typealias Rows = @Sendable (_ sql: String, _ zone: String) async throws -> [[JSONValue]]
    public let schema: DataSchema
    public let clock: DataClock
    let model: DataModel
    let rows: Rows

    public init(schema: DataSchema, clock: DataClock = .now(), model: DataModel, reader: any DataReader) {
        self.init(schema: schema, clock: clock, model: model) { try await reader.rows($0, limit: dataRowLimit + 1, seconds: 20, zone: $1) }
    }
    public init(schema: DataSchema, clock: DataClock, model: DataModel, rows: @escaping Rows) {
        self.schema = schema; self.clock = clock; self.model = model; self.rows = rows
    }

    /// Only the question, the table description and, once, what was wrong with the choices go to the model. Never a row or a result.
    /// `chosen` hears the choices as soon as they are known to work, before the database has counted anything.
    public func ask(_ question: String, chosen: @Sendable (DataPlan) async -> Void = { _ in }) async throws -> DataOutcome {
        var messages = [DataMessage(role: .user, text: question)]
        let system = DataPrompt.system(schema, clock)
        for attempt in 1...2 {
            let text = try await model.reply(system, messages)
            let query: (DataPlan, DataQuery)
            do {
                switch try DataReply(text: text) {
                case .cannotAnswer(let why): return .cannotAnswer(why)
                case .plan(var plan):
                    // Two periods share no dates, so a comparison is one number each; the page draws both over time itself.
                    if plan.compareWith != nil { plan.per = nil }
                    query = (plan, try DataQuery(plan, schema: schema, clock: clock))
                }
            } catch let refusal as DataRefusal {
                guard attempt == 1 else { throw DataRefusal(String(localized: "Claude could not turn this into a question the data can answer. Try other words.")) }
                messages += [DataMessage(role: .assistant, text: text),
                             DataMessage(role: .user, text: "That did not work: \(refusal.message)\nReply with the corrected JSON object.")]
                continue
            }
            await chosen(query.0)
            return .answer(try await run(query.0, query.1))
        }
        throw DataRefusal("unreachable")
    }

    /// The same question with other choices. No model, no network beyond the database.
    public func run(_ plan: DataPlan) async throws -> DataAnswer { try await run(plan, DataQuery(plan, schema: schema, clock: clock)) }

    /// One number over time, and the period it is compared with. nil when the question has no such picture.
    public func trend(_ plan: DataPlan) async -> (now: DataAnswer, before: DataAnswer?)? {
        guard plan.kind == .numbers, plan.per == nil, plan.by.isEmpty, plan.measures.count == 1, !plan.measures[0].anyTime, plan.measures[0].averagePer == nil,
              let period = plan.period, let from = try? DataDay(period.from), let to = try? DataDay(period.to), from.days(to: to) >= 2 else { return nil }
        var over = plan
        (over.compareWith, over.per) = (nil, from.days(to: to) > 62 ? .week : .day)
        guard let now = try? await run(over) else { return nil }
        guard let before = plan.compareWith else { return (now, nil) }
        over.period = before
        return (now, try? await run(over))
    }

    private func run(_ plan: DataPlan, _ query: DataQuery) async throws -> DataAnswer {
        let said = DataNotes()
        let found = try await DataNotes.$current.withValue(said) { try await rows(query.sql, clock.zone) }
        guard found.allSatisfy({ $0.count == query.columns.count }) else {
            throw DataRefusal(String(localized: "The database returned a different number of columns than the question needs."))
        }
        var notes = plan.warnings(clock) + said.all
        if found.count > dataRowLimit { notes.append(String(localized: "Shows the first \(dataRowLimit) rows.")) }
        notes += plan.moneyNotes(schema) + plan.details(schema, sql: query.sql)
        let rows = found.prefix(dataRowLimit).map { row in zip(query.columns, row).map { $0.isGroup ? $1 : ExactNumber.measured($1) } }
        var answer = DataAnswer(plan: plan, query: query, rows: rows, notes: notes)
        answer.isCut = found.count > dataRowLimit
        return answer
    }
}
