import Foundation
import NoodleCore
import NoodleData

/// The ways an answer can be drawn. Its own shape decides which fit, best first.
enum DataForm: String, CaseIterable, Identifiable {
    case line, columns, bars, steps, table
    var id: String { rawValue }

    var title: String {
        switch self {
        case .line: String(localized: "Line")
        case .columns: String(localized: "Columns")
        case .bars: String(localized: "Ranking")
        case .steps: String(localized: "Steps")
        case .table: String(localized: "Table")
        }
    }
    var symbol: String {
        switch self {
        case .line: "chart.xyaxis.line"
        case .columns: "chart.bar"
        case .bars, .steps: "text.alignleft"
        case .table: "tablecells"
        }
    }

    static func fitting(_ answer: DataAnswer) -> [DataForm] {
        let columns = answer.query.columns
        if case .span = columns.first?.kind { 
            // Columns stand on each other, so they only fit one line or parts of a whole.
            return answer.rows.count < 2 ? [.table] : answer.groups.count == 1 && answer.values.count == 1 || answer.adds && answer.groups.count > 1 ? [.line, .columns, .table] : [.line, .table] }
        if columns.first?.isGroup == true { return [.bars, .table] }
        return answer.plan.kind == .funnel ? [.steps, .table] : []
    }
}

extension DataAnswer {
    var groups: [Int] { query.columns.indices.filter { query.columns[$0].isGroup } }
    var values: [Int] { query.columns.indices.filter { !query.columns[$0].isGroup } }
    /// What the picture is about. For people who came back that is the share, the last column.
    var mainValue: Int? { plan.kind == .numbers ? values.first : values.last }
    /// Whether the groups make up a whole. People do not: one person can be in two groups.
    var adds: Bool { !isCut && plan.kind == .numbers && plan.combine == nil && plan.measures.count == 1 && [.rows, .sum].contains(plan.measures[0].count) && plan.measures[0].averagePer == nil }
}

/// An answer over time: one value for every day, week or month, with none left out.
struct DataSeries: Equatable {
    struct Line: Identifiable, Equatable { let id: String; var name: String; var values: [Double?] }
    static let most = 6

    var days: [DataDay]
    var lines: [Line]
    /// Smaller groups the picture leaves out. The table has them.
    var hidden = 0
    let span: DataPlan.Span
    let kind: DataQuery.Column.Kind
    /// Weeks and months that are cut short. They are drawn apart, so they never look like a fall.
    var partial: Set<Int>
    /// A quiet line behind the main one: the period before.
    var before: String?

    init?(_ answer: DataAnswer, _ clock: DataClock) {
        guard case .span(let span)? = answer.query.columns.first?.kind, let main = answer.mainValue else { return nil }
        let columns = answer.query.columns, groups = answer.groups.dropFirst(), known = answer.rows.compactMap { $0.first?.string.flatMap { try? DataDay($0) } }
        guard var day = known.min(), var last = known.max() else { return nil }
        let from = answer.plan.period.flatMap { try? DataDay($0.from) }, to = answer.plan.period.flatMap { try? DataDay($0.to) }
        if let from { day = min(day, from.start(of: span)) }
        if let to { last = max(last, min(to, clock.today).start(of: span)) }
        var days: [DataDay] = []
        // What did not fit is unknown, not zero, and the last day that came may be half there.
        if answer.isCut, let end = known.max() { last = end.adding(-1).start(of: span) }
        while day <= last, days.count < 100_000 { days.append(day); day = span == .month ? day.adding(months: 1) : day.adding(span == .week ? 7 : 1) }
        // One very old date must not push out this year.
        days = days.suffix(1000)
        guard !days.isEmpty else { return nil }
        let place = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($1, $0) })
        // Nobody on a day is a zero for a count, and simply unknown for an average.
        let counted = answer.plan.kind == .numbers && answer.plan.combine == nil && answer.plan.measures.allSatisfy { [.rows, .people, .sum].contains($0.count) }
        let empty = [Double?](repeating: counted ? 0 : nil, count: days.count)
        // Without a split, measures of one kind share the picture. Another kind would need its own scale.
        let drawn = groups.isEmpty ? answer.values.filter { columns[$0].kind == columns[main].kind } : [main]
        var found: [String: [Double?]] = groups.isEmpty ? Dictionary(drawn.map { (columns[$0].title, empty) }) { a, _ in a } : [:]
        for row in answer.rows {
            guard let day = row.first?.string.flatMap({ try? DataDay($0) }), let i = place[day] else { continue }
            for column in drawn {
                let name = groups.isEmpty ? columns[column].title : groups.map { DataFormat.text(row[$0], .group) }.joined(separator: ", ")
                found[name, default: empty][i] = row[column].double
            }
        }
        func total(_ values: [Double?]) -> Double { values.compactMap(\.self).reduce(0, +) }
        let ranked = found.map { Line(id: $0.key, name: $0.key, values: $0.value) }.sorted { (total($1.values), $0.id) < (total($0.values), $1.id) }
        (self.days, self.span, kind) = (days, span, columns[main].kind)
        lines = Array(ranked.prefix(Self.most))
        hidden = ranked.count - lines.count
        partial = Set(days.indices.filter { i in days[i].end(of: span) >= clock.today || span != .day && (from.map { days[i] < $0 } ?? false || to.map { days[i].end(of: span) > $0 } ?? false) })
    }

    /// One number over time, with the period before laid under it day by day.
    init?(_ now: DataAnswer, before: DataAnswer?, named names: (now: String, before: String), _ clock: DataClock) {
        self.init(now, clock)
        guard lines.count == 1 else { return nil }
        lines = [Line(id: "now", name: names.now, values: lines[0].values)]
        if let before, let past = DataSeries(before, clock), let old = past.lines.first {
            lines.append(Line(id: "before", name: names.before, values: days.indices.map { old.values.indices.contains($0) && !past.partial.contains($0) ? old.values[$0] : nil }))
            self.before = "before"
        }
    }

    var bottom: Double { min(0, lines.flatMap(\.values).compactMap(\.self).min() ?? 0) }
    /// "7 Dec", with the year when the picture covers more than one.
    func label(_ i: Int) -> String { DataFormat.day(days[i], span, year: days.first?.text.prefix(4) != days.last?.text.prefix(4)) }
    var top: Double { lines.flatMap(\.values).compactMap(\.self).max() ?? 0 }
    /// The last one that is complete: the fair one to read first.
    var latest: Int { days.indices.last { !partial.contains($0) } ?? days.count - 1 }

    /// Against the one before it, in percent. Not for a cut-short week, which would always look like a fall.
    func change(_ line: Line, at i: Int) -> Double? {
        guard i > 0, !partial.contains(i), !partial.contains(i - 1), let now = line.values[i], let old = line.values[i - 1], old > 0 else { return nil }
        return 100 * (now - old) / old
    }

    /// At most seven dates, always with the last one.
    var ticks: [Int] {
        let step = max(1, Int((Double(days.count) / 7).rounded(.up)))
        return days.indices.filter { (days.count - 1 - $0) % step == 0 }
    }
}

extension DataAnswer {
    /// The one thing to take away, in a sentence. Written here from the rows, so the results never leave the Mac.
    func takeaway(_ clock: DataClock) -> String? {
        if let series = DataSeries(self, clock) { return !plan.by.isEmpty || series.lines.count == 1 ? Self.takeaway(series, adds: adds) : nil }
        guard let main = mainValue, let first = rows.first else { return nil }
        if plan.kind == .funnel, groups.isEmpty { return leak.map { String(localized: "The biggest drop is before “\(query.columns[$0.step].title)”: \($0.lost.formatted()) of \($0.of.formatted()) stop there.") } }
        if groups.isEmpty {
            guard plan.kind == .numbers, let before = plan.compareWith, values.count == 3, let now = first[values[0]].double, let old = first[values[1]].double else { return nil }
            let kind = query.columns[values[0]].kind, period = DataFormat.period(before, clock)
            if now == old { return String(localized: "The same as \(period).") }
            if kind == .percent { return String(localized: "\(DataFormat.text(.double(old), kind)) in \(period).") }
            let gap = DataFormat.text(.double(abs(now - old)), kind)
            return now > old ? String(localized: "\(gap) more than \(period).") : String(localized: "\(gap) less than \(period).")
        }
        let name = groups.map { DataFormat.text(first[$0], query.columns[$0].kind) }.joined(separator: ", "), all = rows.compactMap { $0[main].double }
        guard !plan.lowestFirst, !isCut, rows.count > 1, let top = all.first, top == all.max(), top > 0 else { return nil }
        guard adds, plan.limit == nil, all.allSatisfy({ $0 >= 0 }) else { return String(localized: "\(name) is highest, with \(DataFormat.text(first[main], query.columns[main].kind)).") }
        let whole = all.reduce(0, +), share = { (value: Double) in (value / whole).formatted(.percent.precision(.fractionLength(0))) }
        return all.count > 4 ? String(localized: "\(name) is \(share(top)) of the total. The top three make up \(share(all.prefix(3).reduce(0, +))).") : String(localized: "\(name) is \(share(top)) of the total.")
    }

    /// The step that loses the most people.
    var leak: (step: Int, lost: Int, of: Int)? {
        guard plan.kind == .funnel, groups.isEmpty, let row = rows.first else { return nil }
        let counts = row.dropLast().map { Int($0.double ?? 0) }
        return counts.indices.dropFirst().map { ($0, counts[$0 - 1] - counts[$0], counts[$0 - 1]) }.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0 : nil }
    }

    private static func takeaway(_ series: DataSeries, adds: Bool) -> String? {
        let whole = series.days.indices.filter { !series.partial.contains($0) }
        guard whole.count > 1, let first = series.lines.first else { return nil }
        if series.lines.count > 1 {
            // A group left out of the picture could win a week.
            let leads = series.hidden == 0 && whole.allSatisfy { i in series.lines.dropFirst().allSatisfy { ($0.values[i] ?? 0) < (first.values[i] ?? 0) } }
            guard leads else { return nil }
            let total = series.lines.flatMap { line in whole.compactMap { line.values[$0] } }.reduce(0, +)
            if adds, series.hidden == 0, total > 0 {
                let share = (whole.compactMap { first.values[$0] }.reduce(0, +) / total).formatted(.percent.precision(.fractionLength(0)))
                return switch series.span {
                case .day: String(localized: "\(first.name) leads every day, with \(share) of the total.")
                case .week: String(localized: "\(first.name) leads every week, with \(share) of the total.")
                case .month: String(localized: "\(first.name) leads every month, with \(share) of the total.")
                }
            }
            return switch series.span {
            case .day: String(localized: "\(first.name) is highest every day.")
            case .week: String(localized: "\(first.name) is highest every week.")
            case .month: String(localized: "\(first.name) is highest every month.")
            }
        }
        guard let peak = whole.max(by: { (first.values[$0] ?? 0) < (first.values[$1] ?? 0) }), let value = first.values[peak], value > 0,
              !series.partial.contains(where: { (first.values[$0] ?? 0) > value }) else { return nil }
        let text = DataFormat.text(.double(value), series.kind), day = series.label(peak)
        if peak == series.latest {
            return switch series.span {
            case .day: String(localized: "The latest day is the highest shown: \(text).")
            case .week: String(localized: "The latest full week is the highest shown: \(text).")
            case .month: String(localized: "The latest full month is the highest shown: \(text).")
            }
        }
        return switch series.span {
        case .day: String(localized: "Highest on \(day): \(text).")
        case .week: String(localized: "Highest in the week of \(day): \(text).")
        case .month: String(localized: "Highest in \(day): \(text).")
        }
    }
}
