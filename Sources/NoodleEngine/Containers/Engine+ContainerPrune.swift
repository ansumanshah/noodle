import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    public func pruneContainers(filters: Filters = Filters()) async throws -> ContainerPruneResponse {
        var out = ContainerPruneResponse()
        let cutoff = try Self.untilCutoff(filters)
        for c in containers.values where !c.isRunningLike && filters.matchLabels(c.config.Labels ?? [:]) {
            if let cutoff, c.created >= cutoff { continue }
            if (try? await removeContainer(c.id, force: false)) != nil { out.ContainersDeleted.append(c.id) }
        }
        return out
    }

    /// The `until` filter's time. A value that does not parse is refused: dropping it would widen a prune to everything.
    static func untilCutoff(_ filters: Filters) throws -> Date? {
        guard let s = filters["until"].first else { return nil }
        guard let d = parseUntil(s) else { throw EngineError.badRequest("invalid filter 'until=\(s)'") }
        return d
    }

    /// Docker's timestamps: Unix seconds (`1700000000.5`), RFC 3339 / ISO 8601, or a Go duration before now (`1h30m`).
    static func parseUntil(_ s: String, now: Date = Date()) -> Date? {
        if let t = Double(s), t.isFinite { return Date(timeIntervalSince1970: t) }
        if let d = ISO8601.parse(s) { return d }
        return goDuration(s).map { now.addingTimeInterval(-$0) }
    }

    /// Seconds in a Go duration such as `90s`, `1h30m`, `2h45m10.5s` or `300ms`; nil for anything else.
    static func goDuration(_ s: String) -> Double? {
        let units: [String: Double] = ["ns": 1e-9, "us": 1e-6, "µs": 1e-6, "ms": 1e-3, "s": 1, "m": 60, "h": 3600]
        var rest = Substring(s), total = 0.0, sign = 1.0
        if rest.first == "-" || rest.first == "+" { sign = rest.first == "-" ? -1 : 1; rest = rest.dropFirst() }
        if rest == "0" { return 0 }
        guard !rest.isEmpty else { return nil }
        while !rest.isEmpty {
            let number = rest.prefix { $0.isNumber || $0 == "." }
            rest = rest.dropFirst(number.count)
            let unit = rest.prefix { !$0.isNumber && $0 != "." }
            rest = rest.dropFirst(unit.count)
            guard let n = Double(number), let u = units[String(unit)] else { return nil }
            total += n * u
        }
        return sign * total
    }
}
