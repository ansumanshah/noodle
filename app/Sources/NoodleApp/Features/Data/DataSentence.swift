import NoodleData
import SwiftUI

extension EnvironmentValues {
    /// Pictures of a page for tests show the end at once.
    @Entry var dataArrivesAtOnce = false
}

/// The choices behind an answer as one sentence. Every coloured part can be changed, and the database answers again.
struct DataSentence: View {
    let plan: DataPlan
    let schema: DataSchema
    let clock: DataClock
    let change: ((inout DataPlan) -> Void) -> Void

    var body: some View {
        let fields = plan.usableFields(schema)
        WrapRow(spacing: Space.xs, lineSpacing: Space.xxs) {
            word(subject, 0)
            if !plan.partOnly.isEmpty { word(String(localized: "counting “\(plan.partOnly.map(\.summary).formatted(.list(type: .and)))”"), 0) }
            if let counts = plan.counts, plan.measures[0].source != schema.people, (try? DataQuery(with(.people), schema: schema, clock: clock)) != nil {
                choice(counts == .people ? String(localized: "once per person") : String(localized: "every time"), String(localized: "Count"), 1, binding(counts) { $0.counts = $1 }) {
                    Text("Once per person").tag(DataMeasure.Count.people)
                    Text("Every time").tag(DataMeasure.Count.rows)
                }
            }
            if let per = plan.per {
                choice(Self.name(per), String(localized: "Over time"), 2, binding(plan.per) { $0.setSpan($1) }) { spans }
            }
            if !plan.by.isEmpty {
                word(String(localized: "split by"), 3)
                choice(plan.by.map(\.label).joined(separator: String(localized: " and ")), String(localized: "Split"), 3, binding(plan.by) { $0.by = $1 }) { splits(fields) }
            }
            if let joining { word(joining, 4) }
            choice(DataFormat.period(plan.period, clock).lowercasedFirst(DataPeriodChoice.of(plan.period, clock) != nil), String(localized: "Period"), 4,
                   binding(DataPeriodChoice.of(plan.period, clock)) { plan, choice in if let choice { plan.setPeriod(choice.period(clock)) } }) {
                if DataPeriodChoice.of(plan.period, clock) == nil { Text(DataFormat.period(plan.period, clock)).tag(DataPeriodChoice?.none) }
                ForEach(DataPeriodChoice.allCases) { Text($0.title).tag(DataPeriodChoice?.some($0)) }
            }
            if let before = plan.compareWith {
                word(String(localized: "against"), 5)
                choice(DataFormat.period(before, clock), String(localized: "Compare"), 5, binding(plan.compareWith) { $0.compare(with: $1) }) { comparisons }
            }
            ForEach(Array(plan.filters.enumerated()), id: \.element) { i, filter in
                word(i == 0 ? String(localized: "where") : String(localized: "and"), 6 + i)
                Button { change { $0.remove(filter) } } label: { DataChoiceLabel(text: filter.summary, removes: true) }
                    .buttonStyle(.plain).help("Remove this condition").accessibilityLabel("Remove \(filter.summary)").modifier(DataArrives(order: 6 + i))
            }
            more(fields).modifier(DataArrives(order: 8))
        }
        .font(.title3)
        .motion(Motion.snappy, value: plan)
    }

    /// What could still be added, quieter than what is there.
    private func more(_ fields: [String]) -> some View {
        HStack(spacing: Space.m) {
            if plan.per == nil, plan.canUseSpans { addition("Over time", binding(plan.per) { $0.setSpan($1) }) { spans } }
            if plan.by.isEmpty, !fields.isEmpty { addition("Split", binding(plan.by) { $0.by = $1 }) { splits(fields) } }
            if plan.compareWith == nil, plan.canCompare { addition("Compare", binding(plan.compareWith) { $0.compare(with: $1) }) { comparisons } }
            if !fields.isEmpty {
                Menu {
                    ForEach(fields, id: \.self) { field in
                        Menu(Self.name(field: field, plan, schema)) {
                            conditions(field)
                        }.menuIndicator(.hidden)
                    }
                } label: { DataAdditionLabel(text: "Filter") }.dataMenu().accessibilityLabel("Add a filter")
            }
        }
        .padding(.leading, Space.xs)
    }

    private func conditions(_ field: String) -> some View {
        ForEach(values(field), id: \.self) { value in
            Button(DataCondition.field(field, .is, [value]).summary) { change { $0.add(field: field, is: [value], schema: schema) } }
        }
    }

    /// "over all time", "in the last 30 days", "from Oct 26 – Dec 19". "This month" needs none.
    private var joining: String? {
        guard plan.period != nil else { return String(localized: "over") }
        return switch DataPeriodChoice.of(plan.period, clock) {
        case nil: String(localized: "from")
        case .last7, .last30, .last90: String(localized: "in the")
        default: nil
        }
    }

    private var subject: String {
        if plan.kind == .retention {
            let back = plan.back.map { $0.name.isEmpty ? DataSplit.field($0.source).label : $0.name.lowercasedFirst(true) } ?? ""
            return plan.fromDay == plan.toDay ? String(localized: "People with “\(back)” on day \(plan.fromDay)") : String(localized: "People with “\(back)” on days \(plan.fromDay) to \(plan.toDay)")
        }
        if plan.kind == .funnel { return String(localized: "People") }
        if plan.combine == .percent, plan.measures.count == 2 { return String(localized: "Share of \(plan.measures[1].name.lowercasedFirst(true))") }
        return plan.kind == .numbers && plan.combine == nil && plan.measures.count == 1 && !plan.measures[0].name.isEmpty ? plan.measures[0].name : String(localized: "Counted")
    }

    // MARK: Parts

    private func word(_ text: String, _ order: Int) -> some View { Text(text).foregroundStyle(.secondary).modifier(DataArrives(order: order)) }

    private func choice<Value: Hashable>(_ text: String, _ title: String, _ order: Int, _ selection: Binding<Value>, @ViewBuilder options: () -> some View) -> some View {
        Menu { Picker(title, selection: selection) { options() }.pickerStyle(.inline).labelsHidden() } label: { DataChoiceLabel(text: text) }
            .dataMenu().accessibilityLabel(title).accessibilityValue(text).modifier(DataArrives(order: order))
    }

    private func addition<Value: Hashable>(_ title: LocalizedStringKey, _ selection: Binding<Value>, @ViewBuilder options: () -> some View) -> some View {
        Menu { Picker(title, selection: selection) { options() }.pickerStyle(.inline).labelsHidden() } label: { DataAdditionLabel(text: title) }.dataMenu().accessibilityLabel(title)
    }

    // MARK: Options

    @ViewBuilder private var spans: some View {
        Text("In total").tag(DataPlan.Span?.none)
        ForEach(DataPlan.Span.allCases, id: \.self) { Text(Self.name($0).lowercasedFirst(false)).tag(DataPlan.Span?.some($0)) }
    }
    @ViewBuilder private func splits(_ fields: [String]) -> some View {
        Text("Not split").tag([DataSplit]())
        if !plan.by.isEmpty, !fields.contains(where: { [.field($0)] == plan.by }) { Text(plan.by.map(\.label).joined(separator: ", ")).tag(plan.by) }
        ForEach(fields, id: \.self) { Text(Self.name(field: $0, plan, schema)).tag([DataSplit.field($0)]) }
    }
    @ViewBuilder private var comparisons: some View {
        Text("Not compared").tag(DataPeriod?.none)
        if let given = plan.compareWith, given != plan.period?.before { Text(DataFormat.period(given, clock)).tag(DataPeriod?.some(given)) }
        if let before = plan.period?.before { Text(DataFormat.period(before, clock)).tag(DataPeriod?.some(before)) }
    }

    private func with(_ counts: DataMeasure.Count) -> DataPlan { var plan = plan; plan.counts = counts; return plan }
    private func values(_ field: String) -> [DataValue] {
        guard let column = schema.column(field) else { return [] }
        return column.kind == .bool ? [.bool(true), .bool(false)] : (column.values ?? []).map(DataValue.text)
    }
    private func binding<Value>(_ value: Value, _ set: @escaping (inout DataPlan, Value) -> Void) -> Binding<Value> {
        Binding(get: { value }, set: { new in change { set(&$0, new) } })
    }
    private static func name(_ span: DataPlan.Span) -> String {
        switch span {
        case .day: String(localized: "day by day")
        case .week: String(localized: "week by week")
        case .month: String(localized: "month by month")
        }
    }
    /// `country`, or `users country` when two tables have one.
    private static func name(field: String, _ plan: DataPlan, _ schema: DataSchema) -> String {
        let label = DataSplit.field(field).label
        guard plan.usableFields(schema).count(where: { DataSplit.field($0).label == label }) > 1 else { return label }
        return "\(field.split(separator: ".").dropLast().last ?? "") \(label)"
    }
}

extension String {
    /// "Last 30 days" inside a sentence, or a menu item that starts with a capital.
    func lowercasedFirst(_ lower: Bool) -> String { prefix(1).description.changed(lower) + dropFirst() }
    private func changed(_ lower: Bool) -> String { lower ? lowercased() : uppercased() }
}

extension View {
    fileprivate func dataMenu() -> some View { menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize() }
}

/// A word that can be changed: coloured and underlined like a link, filled under the pointer.
struct DataChoiceLabel: View {
    let text: String
    var removes = false
    @Environment(\.productTone) private var tone
    @State private var hovered = false

    var body: some View {
        HStack(spacing: Space.xxs) {
            Text(text).fontWeight(.medium).lineLimit(1)
            if removes { Image(systemName: "xmark").font(.caption2.weight(.semibold)).opacity(hovered ? 1 : 0.45) }
        }
        .foregroundStyle(tone.ink)
        .padding(.vertical, Space.xxs)
        .overlay(alignment: .bottom) { Rectangle().fill(tone.border).frame(height: 1).opacity(hovered ? 0 : 1) }
        .background { RoundedRectangle(cornerRadius: Space.xs, style: .continuous).fill(tone.soft).padding(.horizontal, -Space.xxs).opacity(hovered ? 1 : 0) }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct DataAdditionLabel: View {
    let text: LocalizedStringKey
    @State private var hovered = false
    var body: some View {
        HStack(spacing: Space.xxs) { Image(systemName: "plus").imageScale(.small); Text(text) }
            .font(.callout).foregroundStyle(hovered ? .primary : .secondary).padding(.vertical, Space.xxs).contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

/// Parts of a new answer come in one after another, in reading order. Reduce Motion only fades them.
struct DataArrives: ViewModifier {
    let order: Int
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dataArrivesAtOnce) private var atOnce
    @State private var here = false

    func body(content: Content) -> some View {
        let shown = here || atOnce
        content.opacity(shown ? 1 : 0).offset(y: shown || reduce ? 0 : Space.xs)
            .onAppear { Motion.animate(Motion.snappy.delay(Double(order) * 0.045)) { here = true } }
    }
}
