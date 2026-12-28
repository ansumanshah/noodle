import Foundation

/// A calendar day as `2026-12-01`. Days are counted in the zone the person lives in; the arithmetic itself needs no zone.
public struct DataDay: Hashable, Comparable, Sendable {
    public let text: String
    private let date: Date

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        return calendar
    }()

    public init(_ text: String) throws {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1900...2200).contains(parts[0]),
              let date = Self.calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              Self.write(date) == String(text.prefix(10)) else { throw DataRefusal("\(text) is not a date like 2026-12-01") }
        self.init(date)
    }

    private init(_ date: Date) { self.date = date; text = Self.write(date) }

    public static func today(in zone: TimeZone, now: Date = Date()) -> DataDay {
        var local = Calendar(identifier: .iso8601)
        local.timeZone = zone
        return DataDay(calendar.date(from: local.dateComponents([.year, .month, .day], from: now)) ?? now)
    }

    private static func write(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func adding(_ days: Int) -> DataDay { DataDay(Self.calendar.date(byAdding: .day, value: days, to: date) ?? date) }
    public func adding(months: Int) -> DataDay { DataDay(Self.calendar.date(byAdding: .month, value: months, to: date) ?? date) }
    public func days(to other: DataDay) -> Int { Self.calendar.dateComponents([.day], from: date, to: other.date).day ?? 0 }
    public static func < (a: DataDay, b: DataDay) -> Bool { a.date < b.date }

    /// The first day of the week (Monday) or month this day is in.
    public func start(of span: DataPlan.Span) -> DataDay {
        switch span {
        case .day: self
        case .week: DataDay(Self.calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date)
        case .month: DataDay(Self.calendar.dateInterval(of: .month, for: date)?.start ?? date)
        }
    }
    public func end(of span: DataPlan.Span) -> DataDay {
        switch span {
        case .day: self
        case .week: start(of: .week).adding(6)
        case .month: start(of: .month).adding(months: 1).adding(-1)
        }
    }
    /// For labels and charts.
    public var utcDate: Date { date }
}

extension DataPlan.Span {
    /// How many days, weeks or months two days touch.
    func count(from: DataDay, to: DataDay) -> Int {
        guard from <= to else { return 0 }
        let (first, last) = (from.start(of: self), to.start(of: self))
        if self == .month { return (0...).first { first.adding(months: $0 + 1) > last }.map { $0 + 1 } ?? 1 }
        return first.days(to: last) / (self == .week ? 7 : 1) + 1
    }
}

/// What "today" is, and whose days are counted.
public struct DataClock: Sendable, Equatable {
    public var today: DataDay
    public var zone: String
    public init(today: DataDay, zone: String) { self.today = today; self.zone = zone }
    public static func now(_ zone: TimeZone = .current) -> DataClock { DataClock(today: .today(in: zone), zone: zone.identifier) }
}

extension DataPlan {
    /// What a person should know before trusting the numbers. Said by code, so it is never forgotten.
    public func warnings(_ clock: DataClock) -> [String] {
        let today = clock.today
        var notes: [String] = []
        let now = period.flatMap { try? (DataDay($0.from), DataDay($0.to)) }
        if let now, now.1 >= today { notes.append(String(localized: "Includes today, which is not over yet.")) }
        if let now, let old = compareWith.flatMap({ try? (DataDay($0.from), DataDay($0.to)) }) {
            let (a, b) = (now.0.days(to: now.1) + 1, old.0.days(to: old.1) + 1)
            let whole = { (period: (DataDay, DataDay)) in period.0 == period.0.start(of: .month) && period.1 == period.1.end(of: .month) }
            if a != b, !(whole(now) && whole(old)) { notes.append(String(localized: "Compares \(a) days with \(b) days.")) }
        }
        if let per, per != .day, let first = now?.0, first > first.start(of: per) {
            notes.append(per == .week ? String(localized: "The first week is not a full one.") : String(localized: "The first month is not a full one."))
        }
        if let per, per != .day {
            let last = now?.1 ?? today, end = last.end(of: per)
            if end >= today {
                notes.append(per == .week ? String(localized: "The last week is not over yet.") : String(localized: "The last month is not over yet."))
            } else if last < end {
                notes.append(per == .week ? String(localized: "The last week is not a full one.") : String(localized: "The last month is not a full one."))
            }
        }
        return notes
    }
}
