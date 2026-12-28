import Foundation
import NoodleCore
import NoodleData

/// A stored value as people read it. Lists and the row panel use the same words.
@MainActor extension RowGrid.Cell {
    init(_ value: JSONValue, _ column: DataSchema.Column, isLink: Bool = false, year: String? = nil) {
        self.init(text: "")
        switch value {
        case .null: (text, look) = (String(localized: "empty"), .empty)
        case .bool(let yes): text = yes ? String(localized: "Yes") : String(localized: "No")
        default:
            let raw = Self.raw(value)
            switch column.kind {
            case .time, .day: text = Self.time(raw, day: column.kind == .day, year: year)
            case .bool: text = ["1", "true"].contains(raw) ? String(localized: "Yes") : String(localized: "No")
            // Numbers stay as they are stored: this is the place to see that.
            case .number: (text, look) = (raw, .number)
            default: text = raw.replacing(/\s*[\n\r\t]+\s*/, with: " ")
            }
            if isLink { look = .link }
        }
    }

    /// Every digit that is stored: 6214.48 is not 6214.
    nonisolated static func raw(_ value: JSONValue) -> String {
        switch value {
        case .int(let whole): String(whole)
        case .double(let number): Int64(exactly: number).map { String($0) } ?? String(number)
        default: value.string ?? ""
        }
    }

    /// Putting a day into words takes longer than drawing it, and a page of rows has few days.
    private static var days: [String: String] = [:]

    /// `2026-12-19 14:05:11.20` as "19 Dec, 14:05". The year is said when it is another one.
    static func time(_ raw: String, day: Bool, year: String?) -> String {
        guard raw.utf8.count >= 10 else { return raw }
        let key = String(raw.prefix(10)), isOther = !key.hasPrefix(year ?? "-")
        let said: String
        if let known = days[key + (isOther ? "y" : "")] { said = known } else {
            guard let date = try? DataDay(key) else { return raw }
            said = DataFormat.day(date, .day, year: isOther)
            // A table of other times would fill it.
            if days.count > 4_000 { days.removeAll(keepingCapacity: true) }
            days[key + (isOther ? "y" : "")] = said
        }
        let clock = raw.dropFirst(11).prefix(5)
        return day || clock.count < 5 ? said : "\(said), \(clock)"
    }
}
