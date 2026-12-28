import Foundation
import NoodleCore
import NoodleData

/// Numbers and dates as people read them.
enum DataFormat {
    static func text(_ value: JSONValue, _ kind: DataQuery.Column.Kind) -> String {
        if case .span(let span) = kind { return value.string.flatMap { try? DataDay($0) }.map { day($0, span) } ?? String(localized: "Unknown") }
        if kind == .group { return value.string ?? String(localized: "Unknown") }
        guard let number = value.double else { return "–" }
        return switch kind {
        case .money(let currency): currency.map { number.formatted(.currency(code: $0)) } ?? number.formatted(.number.precision(.fractionLength(2)))
        case .percent: (number / 100).formatted(.percent.precision(.fractionLength(0...1)))
        case .change: (number / 100).formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)))
        case .days: String(localized: "\(number.formatted(.number.precision(.fractionLength(0...1)))) days")
        default: number.formatted(.number.precision(.fractionLength(0...2)))
        }
    }

    /// On an axis: 1.2K, $3K, 40%.
    static func short(_ value: Double, _ kind: DataQuery.Column.Kind) -> String {
        switch kind {
        case .money(let currency?): value.formatted(.currency(code: currency).notation(.compactName).precision(.fractionLength(0...1)))
        case .percent, .change: (value / 100).formatted(.percent.precision(.fractionLength(0...1)))
        default: value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        }
    }

    static func day(_ day: DataDay, _ span: DataPlan.Span, year: Bool = false) -> String { day.utcDate.formatted(year ? style(span).year() : style(span)) }
    static func style(_ span: DataPlan.Span) -> Date.FormatStyle {
        let style = Date.FormatStyle(timeZone: .gmt)
        return span == .month ? style.month(.abbreviated).year() : style.day().month(.abbreviated)
    }

    static func period(_ period: DataPeriod?, _ clock: DataClock) -> String {
        guard let period else { return DataPeriodChoice.all.title }
        if let known = DataPeriodChoice.of(period, clock) { return known.title }
        guard let from = try? DataDay(period.from), let to = try? DataDay(period.to) else { return "\(period.from) – \(period.to)" }
        // This year goes without saying; any other is said.
        let year = Set([period.from.prefix(4), period.to.prefix(4)]) != [clock.today.text.prefix(4)]
        return from == to ? day(from, .day, year: year) : "\(day(from, .day, year: year)) – \(day(to, .day, year: year))"
    }

    struct Table: Equatable { var columns: [DataQuery.Column]; var rows: [[JSONValue]] }

    /// Over time and split once, each group gets a column of its own: one line per week, not one per week and platform.
    static func table(_ answer: DataAnswer) -> Table {
        let columns = answer.query.columns, long = Table(columns: columns, rows: answer.rows)
        guard columns.count == 3, case .span = columns[0].kind, columns[1].kind == .group, !columns[2].isGroup else { return long }
        var times: [JSONValue] = [], groups: [JSONValue] = [], cells: [[JSONValue]: JSONValue] = [:]
        for row in answer.rows {
            if times.last != row[0] { times.append(row[0]) }
            if !groups.contains(row[1]) { groups.append(row[1]) }
            cells[[row[0], row[1]]] = row[2]
        }
        guard groups.count <= 8 else { return long }
        return Table(columns: [columns[0]] + groups.map { DataQuery.Column(title: text($0, .group), kind: columns[2].kind) },
                     rows: times.map { time in [time] + groups.map { cells[[time, $0]] ?? .null } })
    }

    static func csv(_ answer: DataAnswer) -> String {
        func cell(_ text: String) -> String {
            // A spreadsheet runs a cell that starts like a formula.
            let safe = text.first.map { "=+-@".contains($0) } == true && Double(text) == nil ? "'" + text : text
            return safe.contains { ",\"\n\r".contains($0) } ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
        }
        func plain(_ value: JSONValue) -> String { value.string ?? value.int.map { value.double == Double($0) ? String($0) : value.double.map { String($0) } ?? "" } ?? "" }
        let table = table(answer)
        return ([table.columns.map { cell($0.title) }] + table.rows.map { $0.map { cell(plain($0)) } }).map { $0.joined(separator: ",") }.joined(separator: "\n") + "\n"
    }
}
