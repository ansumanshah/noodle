import Foundation

/// A repo on GitHub or on a company's own GitHub server.
public struct GitHubRepo: Hashable, Sendable, Identifiable {
    public let host: String
    /// `owner/repo`
    public let name: String
    /// What someone types and what is saved: the host only when it is not github.com.
    public var id: String { host == "github.com" ? name : host + "/" + name }

    /// `owner/repo`, `github.example.com/owner/repo`, or the address of either as git or a browser has it.
    public init?(_ text: String) {
        var typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = typed.range(of: "://") { typed = String(typed[scheme.upperBound...]) } else if typed.hasPrefix("git@") { typed = typed.replacing(":", with: "/", maxReplacements: 1) }
        if let at = typed.firstIndex(of: "@"), !typed[..<at].contains("/") { typed = String(typed[typed.index(after: at)...]) }
        var parts = typed.split(separator: "/").map(String.init)
        var host = "github.com"
        // An owner's name has no dot in it, a host always has.
        if let first = parts.first, first.contains(".") { host = first.lowercased(); parts.removeFirst() }
        guard parts.count >= 2, host.wholeMatch(of: /[a-z0-9.\-]+(:[0-9]+)?/) != nil else { return nil }
        let name = parts[0] + "/" + (parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1])
        guard RunnerStore.validRepo(name) else { return nil }
        self.host = host == "www.github.com" ? "github.com" : host
        self.name = name
    }

    /// Only open a job on the expected server and repository, including for records read from disk.
    public func jobURL(_ address: String) -> URL? {
        let prefix = "https://\(host)/\(name)/actions/runs/"
        guard address.lowercased().hasPrefix(prefix.lowercased()),
              address.dropFirst(prefix.count).wholeMatch(of: /[0-9]+\/job\/[0-9]+/) != nil else { return nil }
        return URL(string: address)
    }

    /// Where the API of a host is: GitHub's own, GitHub Enterprise Cloud's, or a server's.
    static func api(_ host: String) -> String {
        if host == "github.com" { return "https://api.github.com" }
        return host.hasSuffix(".ghe.com") ? "https://api.\(host)" : "https://\(host)/api/v3"
    }
}

public struct GitHubRun: Identifiable, Equatable, Sendable {
    public let repo: GitHubRepo
    public let number: Int, runID: Int
    /// The workflow's name, then what the run is about: a commit's or a pull request's title.
    public let workflow: String, title: String
    public let branch: String
    public let result: BuildResult
    public let started: Date
    public let seconds: Int
    public let url: URL?
    public var id: String { repo.id + "#\(runID)" }

    public init(repo: GitHubRepo, runID: Int, number: Int, workflow: String, title: String, branch: String, result: BuildResult, started: Date, seconds: Int, url: URL? = nil) {
        self.repo = repo; self.runID = runID; self.number = number; self.workflow = workflow; self.title = title
        self.branch = branch; self.result = result; self.started = started; self.seconds = seconds; self.url = url
    }

    init?(_ repo: GitHubRepo, _ run: [String: Any], now: Date = .now) {
        let dates = ISO8601DateFormatter()
        func date(_ key: String) -> Date? { (run[key] as? String).flatMap(dates.date(from:)) }
        guard let id = run["id"] as? Int, let status = run["status"] as? String, let started = date("run_started_at") ?? date("created_at") else { return nil }
        let result = BuildResult(status: status, conclusion: run["conclusion"] as? String)
        let end = status == "completed" ? date("updated_at") ?? started : now
        self.init(repo: repo, runID: id, number: run["run_number"] as? Int ?? 0, workflow: run["name"] as? String ?? "", title: run["display_title"] as? String ?? "",
                  branch: run["head_branch"] as? String ?? "", result: result, started: started,
                  seconds: result == .waiting ? 0 : max(0, Int(end.timeIntervalSince(started))),
                  // Only a page of the server itself is ever opened.
                  url: (run["html_url"] as? String).flatMap(URL.init).flatMap { $0.scheme == "https" && $0.host() == repo.host.split(separator: ":").first.map(String.init) ? $0 : nil })
    }
}

public struct GitHubRunJob: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let result: BuildResult
    public let seconds: Int?
    /// The step that failed.
    public let failedStep: String?
    public let url: URL?
    public let steps: [GitHubStep]

    public init(id: Int, name: String, result: BuildResult, seconds: Int?, failedStep: String? = nil,
                url: URL? = nil, steps: [GitHubStep] = []) {
        self.id = id; self.name = name; self.result = result; self.seconds = seconds; self.failedStep = failedStep
        self.url = url
        self.steps = steps
    }

    init?(_ job: [String: Any], repo: GitHubRepo) {
        guard let known = GitHubRunnersAPI.job(job) else { return nil }
        var seen = Set<Int>()
        let steps = (job["steps"] as? [[String: Any]] ?? []).compactMap(GitHubStep.init).filter { seen.insert($0.id).inserted }
        self.init(id: known.id, name: known.name, result: BuildResult(status: known.status, conclusion: known.conclusion),
                  seconds: known.seconds, failedStep: known.failedStep, url: repo.jobURL(known.url), steps: steps)
    }
}

extension BuildResult {
    init(status: String, conclusion: String?) {
        self = switch (status, conclusion) {
        case ("in_progress", _): .running
        case ("completed", "success"): .passed
        case ("completed", "failure"), ("completed", "timed_out"), ("completed", "startup_failure"): .failed
        case ("completed", "cancelled"): .stopped
        case ("completed", _): .unknown
        default: .waiting
        }
    }
}
