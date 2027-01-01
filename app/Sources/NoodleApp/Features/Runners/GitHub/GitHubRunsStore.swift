import Foundation
import NoodleRunners
import Observation

/// Recent runs of the repos someone picked, on whatever machine they ran. Only the names of the repos are saved; the sign-in is git's.
@MainActor @Observable
final class GitHubRunsStore {
    /// What the page needs from the outside, so tests and the demo can answer themselves.
    struct Outside: Sendable {
        var runs: @Sendable (GitHubRepo) async throws -> [GitHubRun]
        var jobs: @Sendable (GitHubRun) async throws -> [GitHubRunJob]
        var repos: @Sendable () async throws -> [GitHubRepo]
        var log: @Sendable (GitHubRepo, GitHubRunJob) async throws -> GitHubJobLog = { _, _ in
            throw ServiceProblem(String(localized: "No log available."))
        }

        static var live: Outside {
            let reader = GitHubRunsReader()
            return Outside(runs: { try await reader.runs($0) }, jobs: { try await reader.jobs($0) }, repos: { try await reader.repos() },
                           log: { try await reader.log($0, job: $1) })
        }
    }
    /// Where the picked repos are kept.
    struct Saved {
        var load: () -> [String], save: ([String]) -> Void
        static var defaults: Saved { Saved(load: { UserDefaults.standard.stringArray(forKey: "githubRunRepos") ?? [] }, save: { UserDefaults.standard.set($0, forKey: "githubRunRepos") }) }
    }
    static let mostRepos = 20

    private static var live: GitHubRunsStore?
    static func shared(demo: Bool) -> GitHubRunsStore {
        if let live, live.demo == demo { return live }
        let made = demo ? DemoGitHubRuns.store() : GitHubRunsStore()
        live = made
        return made
    }

    private(set) var repos: [GitHubRepo]
    private var found: [GitHubRepo: [GitHubRun]] = [:]
    private(set) var problems: [GitHubRepo: ServiceProblem] = [:]
    /// The open run's jobs, or why they cannot be read.
    private(set) var jobs: (id: GitHubRun.ID, jobs: [GitHubRunJob], problem: String?)?
    let demo: Bool
    let outside: Outside
    @ObservationIgnored private let saved: Saved

    init(saved: Saved = .defaults, outside: Outside = .live, demo: Bool = false) {
        self.saved = saved; self.outside = outside; self.demo = demo
        repos = saved.load().compactMap(GitHubRepo.init)
    }

    /// Nil until the first answer.
    var runs: [GitHubRun]? { found.isEmpty ? nil : found.values.flatMap(\.self).sorted { $0.started > $1.started } }
    /// One line, even when every repo fails for the same reason.
    var problem: ServiceProblem? { repos.lazy.compactMap { self.problems[$0] }.first }

    /// Follows exactly these. New ones have to answer first, or nothing changes.
    func follow(_ picked: Set<GitHubRepo>) async throws {
        guard picked.count <= Self.mostRepos else { throw ServiceProblem(String(localized: "Noodle follows up to \(Self.mostRepos) repos.")) }
        let new = picked.subtracting(repos).sorted { $0.id < $1.id }
        let answers = await read(new)
        try Task.checkCancellation()
        for (repo, runs) in try answers.map({ ($0, try $1.get()) }) { found[repo] = runs }
        repos = repos.filter(picked.contains) + new
        found = found.filter { picked.contains($0.key) }
        problems = problems.filter { picked.contains($0.key) }
        saved.save(repos.map(\.id))
    }

    func refresh() async {
        for (repo, answer) in await read(repos) where repos.contains(repo) {
            switch answer {
            case .success(let runs):
                if found[repo] != runs { found[repo] = runs }
                if problems[repo] != nil { problems[repo] = nil }
            case .failure(let error):
                guard !(error is CancellationError) else { continue }
                let problem = error as? ServiceProblem ?? ServiceProblem(error.localizedDescription)
                if problems[repo] != problem { problems[repo] = problem }
            }
        }
    }

    private func read(_ repos: [GitHubRepo]) async -> [(GitHubRepo, Result<[GitHubRun], any Error>)] {
        let ask = outside.runs
        return await withTaskGroup(of: (GitHubRepo, Result<[GitHubRun], any Error>).self) { group in
            for repo in repos {
                group.addTask {
                    // One return after the do/catch: optimized builds lose the answers otherwise (swiftlang/swift#93118).
                    let answer: Result<[GitHubRun], any Error>
                    do { answer = .success(try await ask(repo)) } catch { answer = .failure(error) }
                    return (repo, answer)
                }
            }
            var answers: [(GitHubRepo, Result<[GitHubRun], any Error>)] = []
            for await answer in group { answers.append(answer) }
            return answers
        }
    }

    func loadJobs(_ run: GitHubRun) async {
        let answer: (jobs: [GitHubRunJob], problem: String?)
        do { answer = (try await outside.jobs(run), nil) } catch {
            guard !(error is CancellationError) else { return }
            // One missed answer must not close the job being read.
            answer = (jobs?.id == run.id ? jobs?.jobs ?? [] : [], error.localizedDescription)
        }
        guard !Task.isCancelled else { return }
        if jobs?.id != run.id || jobs?.jobs != answer.jobs || jobs?.problem != answer.problem { jobs = (run.id, answer.jobs, answer.problem) }
    }

    /// Made-up runs, already there when the page opens.
    func showDemo(_ runs: [GitHubRun], jobs: [GitHubRunJob]) {
        found = Dictionary(grouping: runs, by: \.repo)
        repos = found.keys.sorted { $0.id < $1.id }
        if let first = self.runs?.first { self.jobs = (first.id, jobs, nil) }
    }
}
