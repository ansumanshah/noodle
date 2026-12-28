import Foundation

/// The kinds of database Noodle can ask, and how each one writes the few things SQL has no common words for.
///
/// A time is always used as the wall clock of the person asking. Postgres, ClickHouse and SQL Server know time zones. MySQL and SQLite may not,
/// so there the clock changes of the zone are written into the question.
public enum DataEngine: String, Sendable, CaseIterable {
    case postgres, mysql, sqlite, clickhouse, sqlserver

    public var name: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mysql: "MySQL"
        case .sqlite: "SQLite"
        case .clickhouse: "ClickHouse"
        case .sqlserver: "SQL Server"
        }
    }

    // MARK: Names and text

    func name(_ name: String) -> String {
        switch self {
        case .postgres, .sqlite: "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        // Backticks mean a name whatever the server's settings are.
        case .mysql: "`" + name.replacingOccurrences(of: "`", with: "``") + "`"
        case .clickhouse: "`" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`") + "`"
        case .sqlserver: "[" + name.replacingOccurrences(of: "]", with: "]]") + "]"
        }
    }

    func text(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\0", with: "")
        let doubled = "'" + clean.replacingOccurrences(of: "'", with: "''") + "'"
        switch self {
        // Postgres is told to take a backslash as a backslash, and SQLite always does.
        case .postgres, .sqlite: return doubled
        // Whether MySQL does is a setting, so such text is written as bytes.
        case .mysql: return clean.contains("\\") ? "convert(0x\(clean.utf8.map { String(format: "%02x", $0) }.joined()) using utf8mb4)" : doubled
        case .clickhouse: return "'" + clean.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
        case .sqlserver: return Self.serverText(clean)
        }
    }

    func value(_ value: DataValue) -> String {
        switch value {
        case .text(let given): text(given)
        case .bool(let bool) where self == .sqlserver: bool ? "1" : "0"
        default: value.sql
        }
    }

    func table(_ table: DataSchema.Table) -> String { "\(name(table.schema)).\(name(table.relation))" }

    /// A group's label.
    func label(_ column: String, _ kind: DataSchema.Column.Kind) -> String {
        switch self {
        case .postgres: "(\(column))::text"
        case .mysql: kind == .bool ? "case when \(column) then 'true' when not \(column) then 'false' end" : exact(column)
        case .sqlite: kind == .bool ? "case when \(column) then 'true' when not \(column) then 'false' end" : "cast(\(column) as text)"
        case .clickhouse: kind == .bool ? "case when \(column) then 'true' when not \(column) then 'false' end" : "toString(\(column))"
        case .sqlserver: Self.serverLabel(column, isBool: kind == .bool)
        }
    }

    /// MySQL and SQL Server compare words without regard to case, and give rows back that way. Everyone else is exact, so this makes it exact too.
    private func exact(_ column: String) -> String { self == .sqlserver ? Self.serverLabel(column, isBool: false) : "cast(\(column) as char) collate utf8mb4_bin" }

    var ignoresCase: Bool { self == .mysql || self == .sqlserver }

    /// `column` is one of these words. The first half can use an index, the second decides.
    func isOne(_ column: String, of list: String) -> String {
        ignoresCase ? "(\(column) in (\(list)) and \(exact(column)) in (\(list)))" : "\(column) in (\(list))"
    }

    // MARK: Numbers

    /// Makes a division keep everything after the point. MySQL keeps four digits of a decimal unless it is told otherwise.
    var one: String { self == .postgres ? "1.0" : "1e0" }
    var hundred: String { self == .postgres ? "100.0" : "1e2" }
    /// An empty place next to numbers.
    var noNumber: String { self == .postgres ? "null::numeric" : "null" }

    /// Postgres and ClickHouse find the middle themselves. Elsewhere the rows are put in order first, and SQL Server finds it beside the rows.
    func median(_ number: String) -> String? {
        switch self {
        case .postgres: "percentile_cont(0.5) within group (order by \(number))"
        case .clickhouse: "quantileExactInclusive(0.5)(toFloat64(\(number)))"
        case .mysql, .sqlite, .sqlserver: nil
        }
    }

    func lastWhenEmpty(_ column: Int, _ direction: String) -> String {
        self == .mysql ? "c\(column) is null, c\(column) \(direction)" : "\(column + 1) \(direction) nulls last"
    }

    // MARK: Times

    static let sqliteFormat = "'%Y-%m-%d %H:%M:%f'"

    /// The column as the wall clock in `zone`.
    func local(_ raw: String, _ column: DataSchema.Column, _ zone: String) -> String {
        switch self {
        case .postgres: return column.kind == .day ? "\(raw)::timestamptz" : column.isZoneless ? "(\(raw) at time zone 'UTC')" : raw
        case .clickhouse: return column.kind == .day ? "toDateTime64(\(raw), 6, \(text(zone)))" : "toTimeZone(toDateTime64(\(raw), 6), \(text(zone)))"
        case .sqlserver: return Self.serverLocal(raw, column, zone)
        case .mysql:
            // Old apps write a day of zeros where nothing happened.
            let known = "case when \(raw) >= timestamp'1000-01-01 00:00:00' then \(raw) end"
            if column.kind == .day { return "cast(\(known) as datetime)" }
            let minutes = DataZone.minutes(zone) { "\(raw) >= timestamp'\($0)'" }
            return minutes == "0" ? known : "timestampadd(minute, \(minutes), \(known))"
        case .sqlite:
            if column.kind == .day { return "strftime(\(Self.sqliteFormat), \(raw))" }
            let (text, seconds, milliseconds) = ("strftime(\(Self.sqliteFormat), \(raw))", "strftime(\(Self.sqliteFormat), \(raw), 'unixepoch')", "strftime(\(Self.sqliteFormat), \(raw) / 1e3, 'unixepoch')")
            let utc = switch column.clock {
            case .text: text
            case .seconds: seconds
            case .milliseconds: milliseconds
            case .mixed: "case when typeof(\(raw)) = 'text' then \(text) when \(raw) < 1e11 then \(seconds) else \(milliseconds) end"
            }
            let minutes = DataZone.minutes(zone) { "\(utc) >= '\($0)'" }
            if minutes == "0" { return utc }
            let moved = "strftime(\(Self.sqliteFormat), \(utc), (\(minutes)) || ' minutes')"
            // A day written without a time is that day everywhere.
            return column.clock == .mixed ? "case when typeof(\(raw)) = 'text' and length(\(raw)) = 10 then \(text) else \(moved) end" : moved
        }
    }

    /// The same moment in UTC. A plain day begins at the person's own midnight.
    func instant(_ raw: String, _ column: DataSchema.Column, _ zone: String) -> String {
        guard column.kind == .day, self != .postgres else { return local(raw, column, "UTC") }
        let midnight = local(raw, column, zone)
        switch self {
        case .postgres: return midnight
        case .clickhouse: return "toTimeZone(\(midnight), 'UTC')"
        case .sqlserver: return Self.serverInstant(ofDay: raw, zone)
        case .mysql: return "timestampadd(minute, -(\(DataZone.minutes(zone, byWallClock: true) { "\(midnight) >= timestamp'\($0)'" })), \(midnight))"
        case .sqlite: return "strftime(\(Self.sqliteFormat), \(midnight), (-(\(DataZone.minutes(zone, byWallClock: true) { "\(midnight) >= '\($0)'" }))) || ' minutes')"
        }
    }

    /// Midnight of a day, as the wall clock.
    func midnight(_ day: String, _ zone: String) -> String {
        switch self {
        case .postgres: "'\(day)'"
        // As long as the times it is compared with: SQLite compares them as words.
        case .sqlite: "'\(day) 00:00:00.000'"
        case .mysql: "timestamp'\(day) 00:00:00'"
        case .clickhouse: "toDateTime64('\(day) 00:00:00', 6, \(text(zone)))"
        case .sqlserver: Self.serverDay(day)
        }
    }

    /// A moment given with its time of day, as the wall clock.
    func moment(_ value: DataValue, _ zone: String) throws -> String {
        guard self != .postgres else { return self.value(value) }
        guard let found = value.text.wholeMatch(of: /(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})(:\d{2})?/) else { throw DataRefusal("write a time like 2026-12-01 or 2026-12-01 09:30, not \(value.text)") }
        let written = "\(found.output.1) \(found.output.2)\(found.output.3 ?? ":00")"
        return switch self {
        case .mysql: "timestamp'\(written)'"
        case .clickhouse: "toDateTime64('\(written)', 6, \(text(zone)))"
        case .sqlserver: Self.serverDay(written.replacingOccurrences(of: " ", with: "T"))
        case .postgres, .sqlite: "'\(written).000'"
        }
    }

    /// The stored column between two days, a day wider on both sides than the question. The exact edges are checked on the wall clock;
    /// this is what lets the database use its index instead of reading the whole table.
    func near(_ raw: String, _ column: DataSchema.Column, from: DataDay, to: DataDay) -> String? {
        let (first, last) = (from.adding(-1), to.adding(2))
        switch self {
        case .postgres: return nil
        case .mysql: return "\(raw) >= '\(first.text)' and \(raw) < '\(last.text)'"
        case .sqlserver: return "\(raw) >= \(Self.serverDay(first.text)) and \(raw) < \(Self.serverDay(last.text))"
        case .clickhouse: return column.kind == .day ? nil : "\(raw) >= toDateTime64('\(first.text) 00:00:00', 0, 'UTC') and \(raw) < toDateTime64('\(last.text) 00:00:00', 0, 'UTC')"
        case .sqlite:
            if column.clock == .mixed { return nil }
            let scale = column.clock == .milliseconds ? 1000 : 1
            func edge(_ day: DataDay) -> String { column.clock == .text ? "'\(day.text)'" : String(Int(day.utcDate.timeIntervalSince1970) * scale) }
            return "\(raw) >= \(edge(first)) and \(raw) < \(edge(last))"
        }
    }

    func adding(_ days: Int, to time: String) -> String {
        switch self {
        case .postgres: "\(time) + interval '\(days) days'"
        case .mysql: "timestampadd(day, \(days), \(time))"
        case .sqlite: "strftime(\(Self.sqliteFormat), \(time), '\(days) days')"
        case .clickhouse: "addDays(\(time), \(days))"
        case .sqlserver: "dateadd(day, \(days), \(time))"
        }
    }

    func days(from start: String, to end: String) -> String {
        switch self {
        case .postgres: "extract(epoch from \(end) - \(start)) / 86400.0"
        case .mysql: "timestampdiff(microsecond, \(start), \(end)) / 864e8"
        case .sqlite: "(unixepoch(\(end), 'subsec') - unixepoch(\(start), 'subsec')) / 864e2"
        case .clickhouse: "(toUnixTimestamp64Micro(\(end)) - toUnixTimestamp64Micro(\(start))) / 864e8"
        case .sqlserver: "datediff_big(microsecond, \(start), \(end)) / 864e8"
        }
    }

    /// The first day of the day, week or month a time is in, as `2026-12-14`. Weeks start on Monday.
    func start(of span: DataPlan.Span, _ time: String) -> String {
        switch (self, span) {
        case (.postgres, _): "to_char(date_trunc('\(span.rawValue)', \(time)), 'YYYY-MM-DD')"
        case (.sqlserver, _): Self.serverStart(of: span, time)
        case (.mysql, .day): "date_format(\(time), '%Y-%m-%d')"
        case (.mysql, .week): "date_format(timestampadd(day, -weekday(\(time)), \(time)), '%Y-%m-%d')"
        case (.mysql, .month): "date_format(\(time), '%Y-%m-01')"
        case (.sqlite, .day): "date(\(time))"
        case (.sqlite, .week): "date(\(time), '-6 days', 'weekday 1')"
        case (.sqlite, .month): "date(\(time), 'start of month')"
        case (.clickhouse, .day): "toString(toDate32(\(time)))"
        case (.clickhouse, .week): "toString(toStartOfWeek(\(time), 1))"
        case (.clickhouse, .month): "toString(toStartOfMonth(\(time)))"
        }
    }
}

/// How far a zone's clocks are from UTC, for databases that do not know.
enum DataZone {
    /// The minutes to add, as SQL. `after` writes "this time is at or after that moment"; the newest comes first. The moments are in UTC, or what the clocks showed just before.
    static func minutes(_ zone: String, byWallClock: Bool = false, since: Date = Date(timeIntervalSince1970: 0), now: Date = Date(), after: (String) -> String) -> String {
        guard let zone = TimeZone(identifier: zone) else { return "0" }
        let end = now.addingTimeInterval(366 * 86400)
        var changes: [(from: Date, minutes: Int)] = []
        var at = since
        let oldest = zone.secondsFromGMT(for: at) / 60
        while let next = zone.nextDaylightSavingTimeTransition(after: at), next < end {
            let before = zone.secondsFromGMT(for: next.addingTimeInterval(-1))
            changes.append((byWallClock ? next.addingTimeInterval(Double(before)) : next, zone.secondsFromGMT(for: next) / 60))
            at = next
        }
        guard !changes.isEmpty else { return String(oldest) }
        let format = Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                                              locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian))
        return "case " + changes.reversed().map { "when \(after($0.from.formatted(format))) then \($0.minutes)" }.joined(separator: " ") + " else \(oldest) end"
    }
}
