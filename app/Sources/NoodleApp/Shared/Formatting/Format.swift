import Foundation

enum Fmt {
    /// "1 model", "3 models": the count and its noun, plural unless exactly one.
    /// Each noun has its own whole phrases, so a translator never gets a number and a word to join.
    static func count(_ n: Int, _ noun: String) -> String {
        switch noun {
        case "application": n == 1 ? String(localized: "1 application") : String(localized: "\(String(n)) applications")
        case "build": n == 1 ? String(localized: "1 build") : String(localized: "\(String(n)) builds")
        case "image": n == 1 ? String(localized: "1 image") : String(localized: "\(String(n)) images")
        case "job": n == 1 ? String(localized: "1 job") : String(localized: "\(String(n)) jobs")
        case "model": n == 1 ? String(localized: "1 model") : String(localized: "\(String(n)) models")
        case "network": n == 1 ? String(localized: "1 network") : String(localized: "\(String(n)) networks")
        case "pod": n == 1 ? String(localized: "1 pod") : String(localized: "\(String(n)) pods")
        case "project": n == 1 ? String(localized: "1 project") : String(localized: "\(String(n)) projects")
        case "repo": n == 1 ? String(localized: "1 repo") : String(localized: "\(String(n)) repos")
        case "run": n == 1 ? String(localized: "1 run") : String(localized: "\(String(n)) runs")
        case "step": n == 1 ? String(localized: "1 step") : String(localized: "\(String(n)) steps")
        case "stored layer": n == 1 ? String(localized: "1 stored layer") : String(localized: "\(String(n)) stored layers")
        case "tag": n == 1 ? String(localized: "1 tag") : String(localized: "\(String(n)) tags")
        case "volume": n == 1 ? String(localized: "1 volume") : String(localized: "\(String(n)) volumes")
        default: "\(n) \(noun)\(n == 1 ? "" : "s")"
        }
    }

    /// Docker's raw container state, or a machine's, as a word to show.
    static func state(_ raw: String) -> String {
        switch raw {
        case "created": String(localized: "Created")
        case "running": String(localized: "Running")
        case "paused": String(localized: "Paused")
        case "restarting": String(localized: "Restarting")
        case "removing": String(localized: "Removing")
        case "exited": String(localized: "Exited")
        case "dead": String(localized: "Dead")
        case "stopped": String(localized: "Stopped")
        case "failed": String(localized: "Failed")
        case "incomplete": String(localized: "Incomplete")
        default: raw.capitalized
        }
    }

    static func bytes(_ n: Int) -> String {
        // The formatter writes "Zero KB", which reads as an error beside other numbers.
        n == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .binary)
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
