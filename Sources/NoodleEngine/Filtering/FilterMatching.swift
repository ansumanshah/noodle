import Foundation

/// Docker's list-filter semantics shared by containers, networks and volumes.
extension Filters {
    /// Docker matches `name` filters as unanchored regular expressions, so `^web$` means exactly web.
    /// A pattern that is not a valid expression matches nothing.
    public func regexMatches(_ key: String, _ candidate: String) -> Bool {
        let patterns = self[key]
        if patterns.isEmpty { return true }
        return patterns.contains { p in
            guard let re = try? NSRegularExpression(pattern: p) else { return false }
            return re.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil
        }
    }

    /// Container names carry a leading slash in Docker; a pattern may be written with or without it.
    public func nameMatches(_ name: String) -> Bool {
        regexMatches("name", name) || regexMatches("name", "/" + name)
    }

    /// The `publish`/`expose` terms as `port/proto` keys: `80`, `80/udp`, `8000-8010` and `8000-8010/tcp`. The protocol defaults to tcp.
    /// Docker answers a term it cannot read with 400 "invalid filter".
    public func portKeys(_ key: String) throws -> Set<String> {
        var keys = Set<String>()
        for term in self[key] {
            let parts = term.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let range = parts[0].split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count <= 2, (1...2).contains(range.count), parts.count == 1 || ["tcp", "udp", "sctp"].contains(parts[1]),
                  let lo = range[0], let hi = range.last ?? nil, (1...65535).contains(lo), (lo...65535).contains(hi) else {
                throw EngineError.badRequest("invalid filter '\(key)'")
            }
            for port in lo...hi { keys.insert("\(port)/\(parts.count == 2 ? parts[1] : "tcp")") }
        }
        return keys
    }

    /// The first filter key outside `allowed`, which Docker answers with 400 "Invalid filter".
    public func firstUnknownKey(allowed: Set<String>) -> String? {
        // Only `label` has a negated form.
        values.keys.sorted().first { !allowed.contains($0) && !($0 == "label!" && allowed.contains("label")) }
    }
}

public enum FilterKeys {
    public static let containers: Set<String> = ["id", "name", "label", "exited", "status", "ancestor", "before", "since",
                                                 "volume", "network", "publish", "expose", "health", "isolation", "is-task"]
    public static let containerStatuses: Set<String> = ["created", "restarting", "running", "removing", "paused", "exited", "dead"]
    public static let healthValues: Set<String> = ["starting", "healthy", "unhealthy", "none"]
    public static let networks: Set<String> = ["driver", "id", "label", "name", "scope", "type", "dangling"]
    public static let volumes: Set<String> = ["dangling", "driver", "label", "name"]
    public static let images: Set<String> = ["before", "dangling", "label", "reference", "since", "until"]
    public static let imagePrune: Set<String> = ["dangling", "label", "label!", "until"]
    public static let prune: Set<String> = ["label", "label!", "until"]
    public static let volumePrune: Set<String> = ["label", "label!", "all"]
    public static let networkTypes: Set<String> = ["builtin", "custom"]
    public static let scopes: Set<String> = ["local", "swarm", "global"]
}
