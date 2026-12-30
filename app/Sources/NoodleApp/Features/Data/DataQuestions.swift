import NoodleData
import SwiftUI

extension DataSchema.Table {
    /// Make a complete, editable question locally. Only use column names, never samples or answer rows.
    /// Prefer another breakdown of the same measure, then try the other calculation.
    func question(after plan: DataPlan? = nil, skipping groups: Set<DataSplit> = [], includeTable: Bool = true) -> String? {
        guard !name.isEmpty, name.count <= 64, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) else { return nil }
        let previous = plan?.measures.first
        if let plan {
            guard plan.kind == .numbers, plan.measures.count == 1, previous?.source == name,
                  previous?.conditions.isEmpty == true, previous?.divideBy == nil, previous?.averagePer == nil,
                  previous?.latest == nil, previous?.daysFrom == nil, previous?.daysTo == nil,
                  plan.period == nil, plan.compareWith == nil, plan.per == nil, plan.limit == nil, plan.by.count <= 1 else { return nil }
        }
        let group = columns.first { column in
            guard column.kind == .text, column.name != key, Self.categories.contains(column.name.lowercased()) else { return false }
            let field = DataSplit.field("\(name).\(column.name)")
            return plan?.by.contains(field) != true && !groups.contains(field)
        }?.name.replacingOccurrences(of: "_", with: " ")
        let metric = columns.first { column in
            guard column.kind == .number, column.name != key,
                  column.name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return false }
            if let field = previous?.field, field != "\(name).\(column.name)" { return false }
            let label = LocalCalculation.label(column.name).lowercased().split(separator: " (").first
            return label.map { Self.amounts.contains(String($0)) } ?? false
        }
        if let metric, previous?.count != .rows || group == nil {
            let label = LocalCalculation.label(metric.name)
            let subject = includeTable ? String(localized: "\(label) in \(name)") : label
            if let group {
                return previous?.count == .average ? String(localized: "What’s the average \(subject) by \(group)?")
                    : String(localized: "What’s the total \(subject) by \(group)?")
            }
            return previous?.count == .sum ? String(localized: "What’s the average \(subject)?")
                : String(localized: "What’s the total \(subject)?")
        }
        if let group { return String(localized: "How many rows in \(name) per \(group)?") }
        if previous?.count == .rows, plan?.by.isEmpty == true { return nil }
        return String(localized: "How many rows are in \(name)?")
    }

    // Keep suggestions about business categories, away from identifiers and free-form text.
    private static let categories: Set<String> = ["category", "channel", "country", "currency", "department", "device", "plan",
                                                   "platform", "product", "region", "segment", "state", "status", "type"]
    private static let amounts: Set<String> = ["amount", "cost", "net revenue", "profit", "quantity", "revenue", "sales", "total", "units"]
}

extension DataStore {
    var startingQuestions: [String] {
        guard question.isEmpty, aiRestriction == nil, work == nil, let schema = visibleSchema else { return [] }
        let suggestions = schema.suggestions
        guard suggestions.isEmpty, schema.tables.count == 1,
              let first = schema.tables.first?.question(includeTable: false) else { return suggestions }
        return [first]
    }

    /// The Ask page keeps the last question in its field. Never replace an edit.
    var nextQuestion: String? {
        guard work == nil, aiRestriction == nil, !asksForKey, question.isEmpty || question == asked,
              let plan = answer?.plan, let source = plan.measures.first?.source,
              let schema = visibleSchema, let table = schema.table(source),
              let suggestion = table.question(after: plan, includeTable: schema.tables.count > 1), suggestion != asked else { return nil }
        return suggestion
    }

    var chatQuestion: String? {
        guard chat.text.isEmpty, !chat.isAsking, !asksForKey, chat.onDevice || aiRestriction == nil,
              chat.turns.last?.proposal == nil, let table = chatTable else { return nil }
        let plan = chat.turns.last?.answer?.plan
        let sameTable = plan?.measures.first?.source == table.name
        let groups = Set(chat.turns.compactMap { $0.answer?.plan }.filter { $0.measures.first?.source == table.name }.flatMap(\.by))
        guard let suggestion = table.question(after: sameTable ? plan : nil, skipping: groups, includeTable: schema?.tables.count != 1),
              !chat.turns.contains(where: { $0.question == suggestion }) else { return nil }
        return suggestion
    }

    func fillChat(_ question: String) {
        guard !question.isEmpty, question == chatQuestion else { return }
        chat.text = question
        workspace.side = .chat
    }
}

/// A suggestion fills the composer. Sending remains a separate action.
struct DataQuestionButton: View {
    let question: String
    var followUp = false
    let fill: () -> Void
    @Environment(\.productTone) private var tone

    var body: some View {
        Button(action: fill) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                if followUp { Text("Ask next").font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: Space.s) {
                    Text(question).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "arrow.up.left").accessibilityHidden(true)
                }
                .font(.callout.weight(.medium)).foregroundStyle(tone.ink)
            }
            .frame(minHeight: Control.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain).hoverFill(outset: Space.xs)
        .help("Edit this question before sending")
        .accessibilityLabel(Text(question)).accessibilityHint("Fills in the question without sending it.")
        .accessibilityIdentifier("database-suggestion")
    }
}
