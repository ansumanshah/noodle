import NoodleCore
import NoodleData
import SwiftUI

/// An answer as it forms: first what is counted, then the picture that fits it.
struct DataAnswerView: View {
    let store: DataStore
    let plan: DataPlan
    /// nil while the database is still counting.
    let answer: DataAnswer?
    let schema: DataSchema
    @Environment(\.productTone) private var tone
    @State private var chosen: DataForm?
    @State private var copied: String?

    var body: some View {
        let forms = answer.map(DataForm.fitting) ?? [], form = chosen.flatMap { forms.contains($0) ? $0 : nil } ?? forms.first, takeaway = answer?.takeaway(store.clock())
        VStack(alignment: .leading, spacing: Space.page) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .top, spacing: Space.m) {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        if isNumber || takeaway != nil { Text(plan.title).font(.callout.weight(.medium)).foregroundStyle(.secondary).modifier(DataArrives(order: 0)) }
                        if let answer, isNumber { numbers(answer) }
                        if let headline = takeaway ?? (isNumber ? nil : plan.title) {
                            Text(headline).font(isNumber ? .title3 : .title2.weight(.semibold)).foregroundStyle(isNumber ? .secondary : .primary).contentTransition(.opacity)
                                .fixedSize(horizontal: false, vertical: true).modifier(DataArrives(order: 0))
                        }
                    }
                    .textSelection(.enabled)
                    Spacer(minLength: 0)
                    if forms.count > 1, let form { DataFormSwitch(forms: forms, form: Binding(get: { form }, set: { chosen = $0 })).transition(.opacity) }
                }
                DataSentence(plan: plan, schema: schema, clock: store.clock()) { store.change($0) }.disabled(answer == nil)
            }
            if let answer { picture(answer, form).transition(.opacity); foot(answer) } else {
                HStack(spacing: Space.s) { ProgressView().controlSize(.small); Text("Your database is counting…").foregroundStyle(.secondary) }.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .motion(Motion.standard, value: answer)
        .motion(Motion.standard, value: form)
        .motion(Motion.standard, value: store.trend)
        .autoReset($copied, to: nil)
    }

    private var isNumber: Bool { plan.kind != .funnel && plan.per == nil && plan.by.isEmpty }

    @ViewBuilder private func picture(_ answer: DataAnswer, _ form: DataForm?) -> some View {
        if answer.rows.isEmpty {
            Text("Nothing matches these choices.").foregroundStyle(.secondary)
        } else {
            switch form {
            case .line?, .columns?: if let series = DataSeries(answer, store.clock()) { DataTimeChart(series: series, form: form ?? .line) }
            case .bars?: DataRanking(answer: answer) { row in open(answer, row) }
            case .steps?: DataSteps(answer: answer)
            case .table?: DataTable(table: DataFormat.table(answer))
            case nil: if let trend = store.trend { DataTimeChart(series: trend) }
            }
        }
    }

    /// A row of a ranking opens that group over time.
    private func open(_ answer: DataAnswer, _ row: Int) -> (() -> Void)? {
        guard answer.groups.count == 1, let value = answer.rows[row][answer.groups[0]].string, let plan = answer.plan.only(value, schema: schema, clock: store.clock()) else { return nil }
        return { store.show(plan) }
    }

    private func numbers(_ answer: DataAnswer) -> some View {
        let columns = answer.query.columns, row = answer.rows.first ?? []
        return WrapRow(spacing: Space.xl, lineSpacing: Space.s) {
            ForEach(answer.values.filter { row.indices.contains($0) && !(answer.plan.compareWith != nil && $0 % 3 != 0) }, id: \.self) { i in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text(DataFormat.text(row[i], columns[i].kind)).font(ChartStyle.hero).contentTransition(.numericText())
                        if answer.plan.compareWith != nil, row.indices.contains(i + 2), let change = row[i + 2].double { DataChange(percent: change) }
                    }
                    if answer.values.count > 1, answer.plan.compareWith == nil || answer.values.count > 3 { Text(columns[i].title).font(.callout).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func foot(_ answer: DataAnswer) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            if !answer.notes.isEmpty { Text(answer.notes.joined(separator: " ")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
            if store.work == .changing { ProgressView().controlSize(.mini).transition(.opacity) }
            copy(String(localized: "Copy Table"), answer) { DataFormat.csv(answer) }
            // A database of documents has nowhere to paste it.
            if store.address?.kind.isCopied != true { copy(String(localized: "Copy SQL"), answer) { answer.query.sql } }
        }
        .font(.callout)
    }
    private func copy(_ title: String, _ result: DataAnswer, text: @escaping () -> String) -> some View {
        Button(copied == title ? String(localized: "Copied") : title) {
            guard store.canCopy(result) else { return }
            copyToPasteboard(text())
            copied = title
        }.buttonStyle(.plain).foregroundStyle(tone.ink).contentTransition(.opacity)
    }
}

/// Line, columns or table: small, beside the headline, because the first one is usually right.
private struct DataFormSwitch: View {
    let forms: [DataForm]
    @Binding var form: DataForm
    @Environment(\.productTone) private var tone
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(forms) { item in
                Button { form = item } label: {
                    Image(systemName: item.symbol).foregroundStyle(item == form ? tone.ink : .secondary).frame(width: Control.height, height: Control.chipHeight)
                        .background { if item == form { RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(tone.soft).matchedGeometryEffect(id: "form", in: space) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(item.title).accessibilityLabel(item.title).accessibilityAddTraits(item == form ? .isSelected : [])
            }
        }
        .motion(Motion.snappy, value: form)
    }
}

/// The first rows, numbers on the right. Copy Table has the rest.
struct DataTable: View {
    static let most = 500
    let table: DataFormat.Table
    var body: some View {
        if table.rows.count > Self.most { Text("Shows the first \(Self.most) rows. Copy Table has all \(table.rows.count).").font(.callout).foregroundStyle(.secondary) }
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: Space.xl, verticalSpacing: 0) {
                GridRow { ForEach(table.columns.indices, id: \.self) { i in cell(title(i), i).font(.callout).foregroundStyle(.secondary) } }
                ForEach(table.rows.indices.prefix(Self.most), id: \.self) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(table.columns.indices, id: \.self) { i in
                            cell(DataFormat.text(table.rows[row][i], table.columns[i].kind), i).monospacedDigit().textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .scrollIndicators(.automatic)
        .fixedSize(horizontal: false, vertical: true)
    }
    private func title(_ i: Int) -> String { table.columns[i].isGroup ? table.columns[i].title.lowercasedFirst(false) : table.columns[i].title }
    private func cell(_ text: String, _ i: Int) -> some View {
        let trailing = !table.columns[i].isGroup
        return Text(text).lineLimit(1).frame(minWidth: DataMetrics.valueWidth, minHeight: RowSize.height, alignment: trailing ? .trailing : .leading)
            .gridColumnAlignment(trailing ? .trailing : .leading)
    }
}
