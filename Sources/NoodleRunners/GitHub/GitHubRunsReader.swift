import Foundation

/// Reads recent runs wherever they ran, with the sign-in git already has for that host. It starts, stops and changes nothing.
public actor GitHubRunsReader {
    /// One per host: it remembers the last answers, and asking again for an unchanged list costs nothing of the hourly limit.
    private var known: [String: Task<GitHubRunnersAPI, Never>] = [:]
    /// A sign-in a host refused is not sent again, and a host that asks for a pause gets it.
    private var refused: [String: (token: String, problem: ServiceProblem, until: Date)] = [:]
    private var pauses: [String: (token: String?, until: Date)] = [:]
    /// The sign-in a host took, or did not mind. Until then one question goes first and the others wait for how it ends.
    private var proven: [String: String] = [:]
    private var first: [String: [CheckedContinuation<Void, Never>]] = [:]
    private let session: URLSession
    private let token: @Sendable (_ host: String) -> String?
    private let now: @Sendable () -> Date

    public init(session: URLSession = ServiceReader.plain, token: @escaping @Sendable (String) -> String? = { GitHubToken.fill(host: $0) }, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session; self.token = token; self.now = now
    }

    public func runs(_ repo: GitHubRepo, limit: Int = 30) async throws -> [GitHubRun] {
        try await ask(repo.host, about: repo) { api in
            let found = try await api.json(api.request("/repos/\(repo.name)/actions/runs?per_page=\(limit)"), conditional: true)
            return (found["workflow_runs"] as? [[String: Any]] ?? []).compactMap { GitHubRun(repo, $0) }
        }
    }

    /// The first 100 jobs of a run.
    public func jobs(_ run: GitHubRun) async throws -> [GitHubRunJob] {
        try await ask(run.repo.host, about: run.repo) { api in
            let found = try await api.json(api.request("/repos/\(run.repo.name)/actions/runs/\(run.runID)/jobs?filter=latest&per_page=100"))
            return (found["jobs"] as? [[String: Any]] ?? []).compactMap { GitHubRunJob($0, repo: run.repo) }
        }
    }

    public func job(_ repo: GitHubRepo, id: Int) async throws -> GitHubRunJob {
        try await ask(repo.host, about: repo) { api in
            let result = try await api.json(api.request("/repos/\(repo.name)/actions/jobs/\(id)"))
            guard let job = GitHubRunJob(result, repo: repo), job.id == id else { throw RunnerAPIError.http(404) }
            return job
        }
    }

    public func log(_ repo: GitHubRepo, job: GitHubRunJob) async throws -> GitHubJobLog {
        try await ask(repo.host, about: repo) { try await $0.jobLog(repo, job: job) }
    }

    /// The repos someone may read on github.com, the ones pushed to last first.
    public func repos() async throws -> [GitHubRepo] {
        try await ask("github.com", about: nil) { try await $0.repos(adminOnly: false) }.compactMap { GitHubRepo($0.repo) }
    }

    private func ask<Found: Sendable>(_ host: String, about repo: GitHubRepo?, _ question: @Sendable (GitHubRunnersAPI) async throws -> Found) async throws -> Found {
        let api = known[host] ?? Task { [session, token] in
            // Git may take a while to answer, so not on a shared thread.
            let found = await withCheckedContinuation { done in DispatchQueue.global().async { done.resume(returning: token(host)) } }
            return GitHubRunnersAPI(session: session, base: GitHubRepo.api(host)) { found }
        }
        known[host] = api
        let mine = await api.value.token()
        func stopIfRefused() throws {
            if let last = refused[host], last.token == mine, now() < last.until {
                // Asked of git again next time: someone may sign in at any moment.
                if known[host] == api { known[host] = nil }
                throw last.problem
            }
            if let pause = pauses[host], pause.token == mine, now() < pause.until {
                if mine == nil, known[host] == api { known[host] = nil }
                throw Self.words(.limited(retryAfter: nil), host: host, repo: repo, isSignedIn: mine != nil)
            }
        }
        try stopIfRefused()
        var isFirst = false
        if proven[host] != mine ?? "" {
            if first[host] == nil { first[host] = []; isFirst = true } else {
                await withCheckedContinuation { first[host, default: []].append($0) }
                try stopIfRefused()
            }
        }
        defer { if isFirst { first.removeValue(forKey: host)?.forEach { $0.resume() } } }
        do {
            let found = try await question(await api.value)
            proven[host] = mine ?? ""
            return found
        } catch let error as RunnerAPIError {
            if Task.isCancelled { throw CancellationError() }
            if error == .unauthorized || mine == nil, known[host] == api { known[host] = nil }
            let problem = Self.words(error, host: host, repo: repo, isSignedIn: mine != nil)
            // A gateway can refuse a good sign-in for a moment, so it gets another try later.
            if error == .unauthorized, let mine { refused[host] = (mine, problem, now().addingTimeInterval(15 * 60)); proven[host] = nil }
            if case .limited(let wait) = error { pauses[host] = (mine, now().addingTimeInterval(min(max(wait ?? 60, 1), 3600))) }
            throw problem
        }
    }

    private static func words(_ error: RunnerAPIError, host: String, repo: GitHubRepo?, isSignedIn: Bool) -> ServiceProblem {
        let signIn = host == "github.com" ? String(localized: "Sign in to GitHub under Settings.")
            : String(localized: "Clone any repo from \(host) over https once, and git keeps the sign-in Noodle uses.")
        switch error {
        case .unauthorized where isSignedIn: return ServiceProblem(String(localized: "\(host) did not accept the saved sign-in. \(signIn)"), needsSignIn: true)
        case .http(404) where isSignedIn: return ServiceProblem(String(localized: "\(repo?.id ?? host) does not exist, or your sign-in may not read it."))
        case .unauthorized, .http(404), .forbidden where !isSignedIn: return ServiceProblem(String(localized: "There is no sign-in for \(host) on this Mac. \(signIn)"), needsSignIn: true)
        case .forbidden: return ServiceProblem(String(localized: "Your sign-in may not read the runs of \(repo?.id ?? host). It needs the repo scope."))
        case .limited: return ServiceProblem(String(localized: "\(host) is limiting requests. Noodle tries again later."))
        case .network: return ServiceProblem(String(localized: "Could not reach \(host)."))
        default: return ServiceProblem(error.localizedDescription)
        }
    }
}
