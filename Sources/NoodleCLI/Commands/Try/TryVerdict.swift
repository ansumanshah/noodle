import Foundation

/// How a Compose service ended up on one engine, from the container list alone.
enum TryState: Equatable {
    case healthy, running, starting, unhealthy, done, failed(Int), restarting, missing

    /// `State` and `Status` as the container list gives them, such as "running" and "Up 3 minutes (healthy)".
    init(state: String, status: String) {
        switch state {
        case "running" where status.contains("(unhealthy)"): self = .unhealthy
        case "running" where status.contains("(healthy)"): self = .healthy
        case "running" where status.contains("health: starting"): self = .starting
        case "running", "paused": self = .running
        case "restarting": self = .restarting
        case "exited", "dead":
            let code = status.split(separator: "(").dropFirst().first.flatMap { Int($0.prefix { $0 != ")" }) } ?? 1
            self = code == 0 ? .done : .failed(code)
        default: self = .missing
        }
    }

    var works: Bool { [.healthy, .running, .done].contains(self) }
    var isUp: Bool { [.healthy, .running, .starting, .unhealthy, .restarting].contains(self) }
    /// Still on its way: a health check that has not answered, or a service that waits for another by starting again.
    var isSettling: Bool { self == .starting || self == .restarting }

    var text: String {
        switch self {
        case .healthy: "healthy"
        case .running: "running"
        case .starting: "still starting"
        case .unhealthy: "unhealthy"
        case .done: "finished"
        case .failed(let code): "exited with \(code)"
        case .restarting: "restarting over and over"
        case .missing: "not started"
        }
    }

    /// The worse of two copies of one service speaks for it.
    func worse(_ other: TryState) -> TryState { works ? other : self }
}

enum TryVerdict: String {
    case same, works, different, failed, unclear

    /// `there` is nil when the service does not run on another engine. `limited`: the trial left something out that this
    /// service has in real life, so a failure says nothing about Noodle.
    init(there: TryState?, here: TryState, limited: Bool = false) {
        if there == here { self = .same } else if here.works {
            self = there == nil ? .works : .different
        } else if limited { self = .unclear } else {
            self = there?.works == false ? .different : .failed
        }
    }

    var isGood: Bool { self == .same || self == .works }
}
