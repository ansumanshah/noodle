import Foundation

/// One fresh runners response for one repository. A peer is a hint, never a job reservation.
public struct IdleRunners: Sendable {
    public let names: Set<String>
    private let labels: [String: Set<String>]

    init(_ list: [[String: Any]]) {
        var idle: [String: Set<String>] = [:]
        for row in list {
            guard row["status"] as? String == "online", row["busy"] as? Bool == false,
                  let name = row["name"] as? String, name.hasPrefix("noodle-") else { continue }
            let items = row["labels"] as? [[String: Any]] ?? []
            idle[name] = Set(items.compactMap { ($0["name"] as? String)?.lowercased() })
        }
        names = Set(idle.keys)
        labels = idle
    }

    /// Match the most constrained jobs first. Each idle runner can take just one job.
    public func matching(_ jobs: [[String]], kind: RunnerKind, excluding local: Set<String>) -> Int {
        var peers = labels.filter { $0.key.hasPrefix(kind.prefix) && !local.contains($0.key) }
        guard !peers.isEmpty else { return 0 }
        let initial = peers.count
        for job in jobs.sorted(by: { $0.count > $1.count }) {
            let wanted = Set(job.map { $0.lowercased() })
            guard let match = peers.first(where: { wanted.isSubset(of: $0.value) }) else { continue }
            peers.removeValue(forKey: match.key)
            if peers.isEmpty { break }
        }
        return initial - peers.count
    }
}

/// Counts from the last successful poll. Never persist GitHub job payloads or other machines' names.
public struct RunnerQueue: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        case peer, local, capacity, held, checking
    }
    public let repo: String
    public let kind: RunnerKind
    public let queued: Int
    public let reason: Reason

    public init(_ demand: RunnerDemand, peer: Bool, started: Int, active: Int, refused: Bool) {
        repo = demand.repo
        kind = demand.kind
        queued = demand.queued
        if demand.blocked || refused {
            reason = .held
        } else if started + demand.covered >= queued {
            reason = .local
        } else if peer {
            reason = .peer
        } else if active >= kind.cap {
            reason = .capacity
        } else {
            reason = .checking
        }
    }

    public var explanation: String {
        switch reason {
        case .peer: String(localized: "Waiting briefly for another idle runner")
        case .local: String(localized: "Local runner ready or starting")
        case .capacity: String(localized: "Waiting for a free slot on this Mac")
        case .held: String(localized: "New starts on hold")
        case .checking: String(localized: "Checking again on the next poll")
        }
    }
}
