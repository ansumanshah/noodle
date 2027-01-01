import NoodleCore
import NoodleData
import SwiftUI

/// Groups from most to least. The bar is the row itself, so name, size and number are read in one line.
struct DataRanking: View {
    let answer: DataAnswer
    /// Opens one group over time. nil for a row that cannot be opened.
    let open: (Int) -> (() -> Void)?
    @Environment(\.productTone) private var tone
    @State private var showsAll = false
    private static let first = 12

    var body: some View {
        let rows = showsAll ? Array(answer.rows.indices.prefix(DataTable.most)) : Array(answer.rows.indices.prefix(Self.first)), main = answer.mainValue ?? 0, columns = answer.query.columns
        let others = answer.values.filter { $0 != main }, signed = answer.rows.map { $0[main].double ?? 0 }, all = signed.map { max(0, $0) }, top = all.max() ?? 0, whole = all.reduce(0, +)
        let shares = answer.adds && answer.plan.limit == nil && others.isEmpty && whole > 0 && signed == all
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.m) {
                Text(answer.groups.map { columns[$0].title.lowercasedFirst(false) }.joined(separator: ", "))
                Spacer(minLength: 0)
                ForEach(others, id: \.self) { value(columns[$0].title) }
                value(columns[main].title)
                if shares { value(String(localized: "chart.share-of-total", defaultValue: "Share")) }
            }
            .font(.callout).foregroundStyle(.secondary).padding(.leading, Space.s)
            ForEach(rows, id: \.self) { i in
                DataBar(share: top > 0 ? all[i] / top : 0, order: i, action: open(i)) {
                    Text(answer.groups.map { DataFormat.text(answer.rows[i][$0], columns[$0].kind) }.joined(separator: ", ")).fontWeight(.medium).lineLimit(1)
                } numbers: {
                    ForEach(others, id: \.self) { value(DataFormat.text(answer.rows[i][$0], columns[$0].kind)).foregroundStyle(.secondary) }
                    value(DataFormat.text(answer.rows[i][main], columns[main].kind)).fontWeight(.semibold)
                    if shares { value((all[i] / whole).formatted(.percent.precision(.fractionLength(0...1)))).foregroundStyle(.secondary) }
                }
            }
            if answer.rows.count > Self.first {
                Button(showsAll ? "Show Fewer" : "Show All \(min(answer.rows.count, DataTable.most))") { showsAll.toggle() }.buttonStyle(.plain).foregroundStyle(tone.ink).font(.callout).padding(.horizontal, Space.s)
            }
        }
        .motion(Motion.standard, value: showsAll)
        .motion(Motion.standard, value: answer.rows)
    }

    private func value(_ text: String) -> some View { Text(text).monospacedDigit().lineLimit(1).frame(minWidth: DataMetrics.valueWidth, alignment: .trailing) }
}

/// A row with its size drawn behind its name. The numbers stand clear of the bar.
struct DataBar<Name: View, Numbers: View>: View {
    let share: Double
    let order: Int
    var action: (() -> Void)?
    @ViewBuilder let name: Name
    @ViewBuilder let numbers: Numbers
    @Environment(\.productTone) private var tone
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dataArrivesAtOnce) private var atOnce
    @State private var hovered = false
    @State private var drawn = false

    var body: some View {
        if let action {
            Button(action: action) { row }.buttonStyle(.plain).onHover { hovered = $0 }.help("Show this over time")
        } else { row }
    }

    private var row: some View {
        HStack(spacing: Space.m) {
            name.padding(.horizontal, Space.s).frame(maxWidth: .infinity, minHeight: Control.height, alignment: .leading)
                .background(alignment: .leading) {
                    GeometryReader { space in
                        RoundedRectangle(cornerRadius: Space.xs, style: .continuous).fill(tone.base.opacity(hovered ? ChartStyle.barHovered : ChartStyle.bar))
                            .frame(width: max(Space.xxs, space.size.width * (drawn || atOnce || reduce ? share : 0)))
                    }
                }
            numbers
        }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .onAppear { Motion.animate(Motion.heavy.delay(Double(min(order, 12)) * 0.03)) { drawn = true } }
    }
}

/// People from step to step, with how many leave in between. The biggest loss stands out.
struct DataSteps: View {
    let answer: DataAnswer

    var body: some View {
        let counts = answer.rows[0].dropLast().map { $0.double ?? 0 }, first = max(1, counts.first ?? 1), leak = answer.leak?.step
        VStack(alignment: .leading, spacing: 0) {
            ForEach(counts.indices, id: \.self) { i in
                if i > 0 {
                    let lost = counts[i - 1] - counts[i], share = counts[i - 1] > 0 ? lost / counts[i - 1] : 0
                    HStack(spacing: Space.xs) {
                        Image(systemName: "arrow.turn.down.right").imageScale(.small)
                        Text(lost > 0 ? "\(Int(lost).formatted()) stop here, \(share < 0.01 ? String(localized: "under 1%") : share.formatted(.percent.precision(.fractionLength(0))))" : "Everyone goes on")
                        if i == leak { Text("Biggest loss").foregroundStyle(.secondary) }
                    }
                    .font(.callout.weight(i == leak ? .semibold : .regular)).foregroundStyle(i == leak ? .primary : .secondary)
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
                }
                DataBar(share: counts[i] / first, order: i * 2) {
                    Text(answer.query.columns[i].title).fontWeight(.medium).lineLimit(1)
                } numbers: {
                    Text(Int(counts[i]).formatted()).fontWeight(.semibold).monospacedDigit().frame(minWidth: DataMetrics.valueWidth, alignment: .trailing)
                    Text((counts[i] / first).formatted(.percent.precision(.fractionLength(0...1)))).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: DataMetrics.valueWidth, alignment: .trailing)
                }
            }
        }
        .motion(Motion.standard, value: answer.rows)
    }
}
