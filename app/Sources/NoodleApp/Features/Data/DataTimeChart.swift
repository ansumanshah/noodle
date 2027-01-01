import Charts
import NoodleCore
import NoodleData
import SwiftUI

/// Values over time. The numbers sit above the picture, for the last full week at first and for the one under the pointer after that.
struct DataTimeChart: View {
    let series: DataSeries
    var form = DataForm.line
    @Environment(\.productTone) private var tone
    @State private var pointed: Int?

    private var shown: Int { min(pointed ?? series.latest, series.days.count - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            readings
            DataPlot(series: series, form: form, colors: colors, pointed: $pointed).frame(height: DataMetrics.chartHeight)
            if series.hidden > 0 { Text("Shows the \(series.lines.count) biggest groups. The table has all of them.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var colors: [Color] { Self.colors(series, tone) }
    static func colors(_ series: DataSeries, _ tone: WorkspaceStyle.Tone) -> [Color] {
        series.before != nil ? [tone.base, Color.secondary.opacity(0.55)] : series.lines.count == 1 ? [tone.base] : ServicePalette.colors
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(when).font(.callout).foregroundStyle(.secondary).contentTransition(.numericText())
            WrapRow(spacing: Space.xl, lineSpacing: Space.s) {
                ForEach(Array(series.lines.enumerated()), id: \.element.id) { i, line in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                            Text(DataFormat.text(line.values[shown].map(JSONValue.double) ?? .null, series.kind)).font(.title2.weight(.semibold).monospacedDigit()).contentTransition(.numericText())
                            if series.before == nil, let change = series.change(line, at: shown) { DataChange(percent: change) }
                        }
                        if series.lines.count > 1 {
                            HStack(spacing: Space.xs) {
                                Capsule().fill(colors[i % colors.count]).frame(width: Space.m, height: ChartStyle.line)
                                Text(line.name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .motion(Motion.snappy, value: shown)
    }

    private var when: String {
        let day = series.label(shown), cut = series.partial.contains(shown)
        return switch series.span {
        case .day: cut ? String(localized: "\(day), so far") : day
        case .week: cut ? String(localized: "Week of \(day), not a full one") : String(localized: "Week of \(day)")
        case .month: cut ? String(localized: "\(day), not a full month") : day
        }
    }
}

/// Up or down in percent. Grey on purpose: whether up is good depends on what is counted.
struct DataChange: View {
    let percent: Double
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: percent > 0 ? "arrow.up" : percent < 0 ? "arrow.down" : "equal").imageScale(.small).accessibilityLabel(percent > 0 ? String(localized: "chart.up", defaultValue: "Up") : percent < 0 ? String(localized: "chart.down", defaultValue: "Down") : String(localized: "No change"))
            Text((abs(percent) / 100).formatted(.percent.precision(.fractionLength(0...1)))).monospacedDigit().contentTransition(.numericText())
        }
        .lineLimit(1).fixedSize()
        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
    }
}

/// The drawing alone. Cut-short weeks are dashed in a line and pale in columns.
struct DataPlot: View {
    let series: DataSeries
    var form = DataForm.line
    let colors: [Color]
    var small = false
    @Binding var pointed: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dataArrivesAtOnce) private var atOnce
    @State private var drawn = false

    var body: some View {
        Group { if form == .columns { columns } else { line } }
            .chartLegend(.hidden)
            .chartYScale(domain: series.bottom * 1.06...max(1e-9, (form == .columns ? stacked : series.top) * 1.06))
            .chartYAxis {
                if !small {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { mark in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: Control.hairline)).foregroundStyle(Color.primary.opacity(ChartStyle.grid))
                        AxisValueLabel { if let value = mark.as(Double.self) { Text(DataFormat.short(value, series.kind)).monospacedDigit() } }
                    }
                }
            }
            .chartOverlay { chart in
                GeometryReader { space in
                    if !small, let plot = chart.plotFrame.map({ space[$0] }) {
                        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                            guard case .active(let point) = phase, plot.width > 0 else { pointed = nil; return }
                            let part = (point.x - plot.minX) / plot.width, count = Double(series.days.count)
                            pointed = min(max(Int(form == .columns ? part * count : (part * (count - 1)).rounded()), 0), series.days.count - 1)
                        }
                    }
                }
            }
            // The picture is drawn from left to right, once.
            .mask(alignment: .leading) { Rectangle().scaleEffect(x: drawn || atOnce || reduce ? 1 : 0, anchor: .leading).padding(.vertical, -Space.m) }
            .opacity(drawn || atOnce ? 1 : 0)
            .onAppear { Motion.animate(Motion.heavy) { drawn = true } }
            .motion(Motion.standard, value: series)
            .motion(Motion.standard, value: form)
            .accessibilityHidden(small)
    }

    private var stacked: Double { series.days.indices.map { i in series.lines.compactMap { $0.values[i] }.reduce(0, +) }.max() ?? 0 }
    private func color(_ i: Int) -> Color { colors[i % colors.count] }

    private var line: some View {
        Chart {
            ForEach(Array(series.lines.enumerated()), id: \.element.id) { i, line in
                if series.lines.count == 1 {
                    ForEach(full(line), id: \.x) { point in
                        AreaMark(x: .value("Time", point.x), y: .value("Value", point.y), series: .value("Group", "\(line.id) area")).foregroundStyle(color(i).opacity(ChartStyle.area)).interpolationMethod(.monotone)
                    }
                }
                ForEach(full(line), id: \.x) { point in
                    LineMark(x: .value("Time", point.x), y: .value("Value", point.y), series: .value("Group", line.id)).foregroundStyle(color(i)).interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: line.id == series.before ? 1.5 : ChartStyle.line, lineCap: .round, lineJoin: .round))
                        .accessibilityLabel("\(line.name), \(DataFormat.day(series.days[point.x], series.span))").accessibilityValue(DataFormat.text(.double(point.y), series.kind))
                }
                ForEach(cut(line), id: \.name) { part in
                    ForEach(part.points, id: \.x) { point in
                        LineMark(x: .value("Time", point.x), y: .value("Value", point.y), series: .value("Group", part.name)).foregroundStyle(color(i).opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: ChartStyle.line, lineCap: .round, dash: [1, 5]))
                    }
                }
            }
            if let pointed, series.days.indices.contains(pointed) {
                RuleMark(x: .value("Time", pointed)).foregroundStyle(Color.primary.opacity(0.18)).lineStyle(StrokeStyle(lineWidth: 1))
                ForEach(Array(series.lines.enumerated()), id: \.element.id) { i, line in
                    if let value = line.values[pointed] { PointMark(x: .value("Time", pointed), y: .value("Value", value)).foregroundStyle(color(i)).symbolSize(ChartStyle.point) }
                }
            }
        }
        .chartXScale(domain: 0...max(1, series.days.count - 1))
        .chartXAxis {
            if !small {
                AxisMarks(values: series.ticks) { mark in
                    if let i = mark.as(Int.self) {
                        // At an edge a centered label would be cut off.
                        AxisValueLabel(anchor: i == 0 ? .topLeading : i == series.days.count - 1 ? .topTrailing : .top) { Text(DataFormat.day(series.days[i], series.span)) }
                    }
                }
            }
        }
    }

    private var columns: some View {
        Chart {
            ForEach(Array(series.lines.enumerated()), id: \.element.id) { i, line in
                ForEach(series.days.indices, id: \.self) { day in
                    if let value = line.values[day] {
                        BarMark(x: .value("Time", "\(day)"), y: .value("Value", value), width: .ratio(0.72))
                            .foregroundStyle(color(i).opacity(series.partial.contains(day) ? 0.35 : pointed == nil || pointed == day ? 1 : 0.55))
                            .accessibilityLabel("\(line.name), \(DataFormat.day(series.days[day], series.span))").accessibilityValue(DataFormat.text(.double(value), series.kind))
                    }
                }
            }
        }
        .chartXScale(domain: series.days.indices.map { "\($0)" })
        .chartXAxis {
            if !small {
                AxisMarks(values: series.ticks.map { "\($0)" }) { mark in
                    if let i = mark.as(String.self).flatMap({ Int($0) }) { AxisValueLabel { Text(DataFormat.day(series.days[i], series.span)) } }
                }
            }
        }
    }

    private struct Point { let x: Int; let y: Double }
    private func full(_ line: DataSeries.Line) -> [Point] { series.days.indices.filter { !series.partial.contains($0) }.compactMap { i in line.values[i].map { Point(x: i, y: $0) } } }
    /// From each cut-short week to its full neighbour.
    private func cut(_ line: DataSeries.Line) -> [(name: String, points: [Point])] {
        series.partial.sorted().compactMap { i in
            let points = (series.partial.contains(i - 1) || i == series.days.count - 1 ? [i - 1, i] : [i, i + 1]).compactMap { j in
                series.days.indices.contains(j) ? line.values[j].map { Point(x: j, y: $0) } : nil
            }
            return points.count == 2 ? ("\(line.id) cut \(i)", points) : nil
        }
    }
}
