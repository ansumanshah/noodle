import Foundation

enum Fmt {
    /// "1 model", "3 models": the count and its noun, plural unless exactly one.
    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    static func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .binary)
    }
    nonisolated(unsafe) private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f
    }()
    static func ago(_ unix: Int) -> String {
        unix <= 0 ? "—" : rel.localizedString(for: Date(timeIntervalSince1970: TimeInterval(unix)), relativeTo: .now)
    }
    /// An RFC 3339 time as people write it, such as "6 Nov 2026 at 2:30 PM". Text that is no time stays as it is.
    static func moment(_ text: String, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        guard let date = (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601)) else { return text }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
        style.timeZone = timeZone
        return date.formatted(style)
    }
    static func percent(_ v: Double) -> String { String(format: "%.1f%%", v) }
}
