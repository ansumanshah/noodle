import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleRunners

final class RunnersStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], String))?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request)
        let (code, headers, body) = Self.handler?(request) ?? (500, [:], "")
        guard sendResponse(status: code, headers: headers) else { return }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

let runnerSecret = "ghp_SECRETTOKEN123"

func stubbedAPI(_ handler: @escaping (URLRequest) -> (Int, [String: String], String)) -> GitHubRunnersAPI {
    RunnersStub.handler = handler
    RunnersStub.seen = []
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RunnersStub.self]
    return GitHubRunnersAPI(session: URLSession(configuration: config)) { runnerSecret }
}

@Suite(.serialized) struct RunnersAPITests {
    @Test func jitRequestKeepsTheTokenInTheHeaderOnly() throws {
        let api = GitHubRunnersAPI { runnerSecret }
        let r = api.jitRequest("o/r", name: "noodle-linux-ab12", labels: RunnerLabels.linux)
        #expect(r.url?.path == "/repos/o/r/actions/runners/generate-jitconfig")
        #expect(r.httpMethod == "POST")
        #expect(api.request("/repos/o/r/actions/runs").cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer " + runnerSecret)
        #expect(!r.urlString.contains(runnerSecret))
        let body = try #require(r.httpBody)
        #expect(!String(decoding: body, as: UTF8.self).contains(runnerSecret))
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["labels"] as? [String] == RunnerLabels.linux)
        #expect(json["runner_group_id"] as? Int == 1)
        let args = RunnerPin.dockerArguments(name: "noodle-linux-ab12", repo: "o/r")
        #expect(args.contains("/var/run/docker.sock:/var/run/docker.sock") && args.contains("--rm"))
        #expect(!args.joined().contains(runnerSecret))
    }

    @Test func queuedJobsAndJitConfigThroughAStubbedSession() async throws {
        let api = stubbedAPI { r in
            let p = r.urlPath
            if p.hasSuffix("/actions/runs") { return (200, [:], #"{"workflow_runs":[{"id":7,"status":"queued"},{"id":8,"status":"completed"}]}"#) }
            if p.hasSuffix("/runs/7/jobs") {
                return (200, [:], #"""
                {"jobs":[{"id":1,"name":"a","status":"queued","labels":["self-hosted","noodle"],"html_url":"u"},\#
                {"id":2,"name":"b","status":"in_progress","labels":["x"]}]}
                """#)
            }
            return (201, [:], #"{"runner":{"id":42},"encoded_jit_config":"CFG"}"#)
        }
        let jobs = try await api.queuedJobs("o/r")
        #expect(jobs.map(\.id) == [1])
        let jit = try await api.jitConfig("o/r", name: "n", labels: ["x"])
        #expect(jit.config == "CFG" && jit.id == 42)
        #expect(RunnersStub.seen.allSatisfy { !$0.urlString.contains(runnerSecret) })
    }

    @Test func queuedJobsAskOnlyForActiveRunsAndPageThroughJobs() async throws {
        let api = stubbedAPI { r in
            let url = r.urlString
            if url.contains("status=queued") { return (200, [:], #"{"workflow_runs":[{"id":7,"status":"queued"}]}"#) }
            if url.contains("status=in_progress") { return (200, [:], #"{"workflow_runs":[{"id":7,"status":"queued"},{"id":9,"status":"in_progress"}]}"#) }
            if url.contains("status=waiting") { return (200, [:], #"{"workflow_runs":[{"id":11,"status":"waiting"}]}"#) }
            if url.contains("/actions/runs?") { return (200, [:], #"{"workflow_runs":[{"id":9,"status":"in_progress"},{"id":5,"status":"completed"}]}"#) }
            let page = URLComponents(string: url)?.queryItems?.first { $0.name == "page" }?.value.flatMap { Int($0) } ?? 0
            // Run 9 has a full page each time: the loop must stop at its cap. Run 11 has exactly one full page.
            let count = url.contains("/runs/7/") ? 1 : 100, total = url.contains("/runs/11/") ? 100 : 10_000
            let jobs = (0..<count).map { #"{"id":\#(page * 1000 + $0),"status":"queued","labels":["noodle"]}"# }.joined(separator: ",")
            return (200, [:], #"{"total_count":\#(total),"jobs":["# + jobs + "]}")
        }
        let jobs = try await api.queuedJobs("o/r")
        let urls = RunnersStub.seen.map(\.urlString)
        #expect(urls.filter { $0.contains("/actions/runs?") }.count == 4)
        #expect(urls.filter { $0.contains("/runs/7/jobs?filter=latest&per_page=100&page=1") }.count == 1)  // run 7 once, though listed twice
        #expect(urls.filter { $0.contains("/runs/9/jobs") }.count == 5)
        #expect(urls.filter { $0.contains("/runs/11/jobs") }.count == 1)  // total_count reached: no empty second page
        #expect(jobs.count == 1 + 500 + 100)
    }

    /// GitHub's status filter leaves out a queued re-run attempt; only the unfiltered list shows it.
    @Test func aQueuedReRunMissingFromTheStatusFilterIsStillSeen() async throws {
        let api = stubbedAPI { r in
            let url = r.urlString
            if url.contains("status=") { return (200, [:], #"{"workflow_runs":[]}"#) }
            if url.contains("/actions/runs?") { return (200, [:], #"{"workflow_runs":[{"id":7,"status":"queued","run_attempt":2}]}"#) }
            return (200, [:], #"{"total_count":1,"jobs":[{"id":1,"status":"queued","labels":["self-hosted","noodle-macos"]}]}"#)
        }
        #expect(try await api.queuedJobs("o/r").map(\.id) == [1])
    }

    @Test func deletingARunnerSaysWhetherGitHubAccepted() async throws {
        nonisolated(unsafe) var answer: (Int, [String: String]) = (204, [:])
        let api = stubbedAPI { r in
            #expect(r.httpMethod == "DELETE" && r.urlPath == "/repos/o/r/actions/runners/5")
            return (answer.0, answer.1, "")
        }
        #expect(try await api.removeRunner("o/r", id: 5))
        answer = (422, [:])  // running a job
        #expect(try await !api.removeRunner("o/r", id: 5))
        answer = (404, [:])  // removed in GitHub's settings, or the repo is gone: the local runner may end
        #expect(try await api.removeRunner("o/r", id: 5))
        answer = (403, [:])  // no access: refused
        #expect(try await !api.removeRunner("o/r", id: 5))
        answer = (401, [:])
        await #expect(throws: RunnerAPIError.unauthorized) { _ = try await api.removeRunner("o/r", id: 5) }
        answer = (403, ["x-ratelimit-remaining": "0"])
        await #expect(throws: RunnerAPIError.limited(retryAfter: nil)) { _ = try await api.removeRunner("o/r", id: 5) }
    }

    @Test func jobLookupSkipsRunsOlderThanTheRunner() async throws {
        let api = stubbedAPI { r in
            if r.urlPath.hasSuffix("/actions/runs") {
                return (200, [:], #"{"workflow_runs":[{"id":1,"updated_at":"2026-01-01T10:00:00Z"},{"id":2,"updated_at":"2026-01-01T08:00:00Z"}]}"#)
            }
            return (200, [:], #"{"jobs":[]}"#)
        }
        let started = try #require(ISO8601DateFormatter().date(from: "2026-01-01T09:00:00Z"))
        #expect(try await api.job("o/r", ranOn: "noodle-linux-a", since: started) == nil)
        #expect(RunnersStub.seen.map(\.urlPath) == ["/repos/o/r/actions/runs", "/repos/o/r/actions/runs/1/jobs"])
    }

    @Test func limitsAndAuthFailuresSurface() async {
        let limited = stubbedAPI { _ in (429, ["Retry-After": "120"], "") }
        await #expect(throws: RunnerAPIError.limited(retryAfter: 120)) { _ = try await limited.queuedJobs("o/r") }
        let denied = stubbedAPI { _ in (401, [:], "") }
        await #expect(throws: RunnerAPIError.unauthorized) { _ = try await denied.queuedJobs("o/r") }
        #expect(!RunnerAPIError.unauthorized.localizedDescription.contains(runnerSecret))
    }

    @Test func adminReposKeepsOnlyAdminRepos() async throws {
        let api = stubbedAPI { _ in
            (200, [:], #"""
            [{"full_name":"o/a","private":true,"permissions":{"admin":true}},\#
            {"full_name":"o/b","private":false,"permissions":{"admin":false}},\#
            {"full_name":"o/c","private":false,"permissions":{"admin":true}}]
            """#)
        }
        let repos = try await api.adminRepos()
        #expect(repos.map(\.repo) == ["o/a", "o/c"])
        #expect(repos.map(\.isPrivate) == [true, false])
        #expect(RunnersStub.seen.first?.url?.path == "/user/repos")
    }

    @Test func visibilityAndJobTimesThroughAStubbedSession() async throws {
        let api = stubbedAPI { r in
            let p = r.urlPath
            if p == "/repos/o/pub" { return (200, [:], #"{"private":false}"#) }
            if p == "/repos/o/priv" { return (200, [:], #"{"private":true}"#) }
            if p.hasSuffix("/actions/runs") { return (200, [:], #"{"workflow_runs":[{"id":7}]}"#) }
            return (200, [:], #"""
            {"jobs":[{"id":1,"name":"j","status":"completed","runner_name":"noodle-linux-a",\#
            "conclusion":"failure","steps":[{"conclusion":"failure","name":"Compile"}],\#
            "started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:01:30Z"}]}
            """#)
        }
        let priv = try await api.isPrivate("o/priv"), pub = try await api.isPrivate("o/pub")
        #expect(priv && !pub)
        let finished = try await api.job("o/r", ranOn: "noodle-linux-a")
        #expect(finished?.seconds == 90)
        #expect(finished?.failedStep == "Compile")
    }

    @Test func forbiddenIsARateLimitOnlyWithTheHeaders() async {
        let plain = stubbedAPI { _ in (403, [:], "") }
        await #expect(throws: RunnerAPIError.forbidden) { _ = try await plain.queuedJobs("o/r") }
        let empty = stubbedAPI { _ in (403, ["x-ratelimit-remaining": "0"], "") }
        await #expect(throws: RunnerAPIError.limited(retryAfter: nil)) { _ = try await empty.queuedJobs("o/r") }
        let after = stubbedAPI { _ in (403, ["Retry-After": "30"], "") }
        await #expect(throws: RunnerAPIError.limited(retryAfter: 30)) { _ = try await after.queuedJobs("o/r") }
        var b = RunnerBackoff()
        #expect(b.failure(.forbidden) == nil)
    }

    @Test func workflowPathsArePercentEncoded() async throws {
        let api = stubbedAPI { _ in (200, [:], "x") }
        _ = try await api.file("o/r", path: ".github/workflows/my flow#1.yml")
        #expect(RunnersStub.seen.last?.url?.absoluteString.hasSuffix("/contents/.github/workflows/my%20flow%231.yml") == true)
    }

    @Test func aRunnerThatJustWentBusyDoesNotStartAnExtraOne() async throws {
        // Poll 1: one job queued, nothing covers it. Poll 2: our runner took it (busy, so not idle, past the starting
        // window) but GitHub still lists the job as queued. The shortfall shows on poll 2 only if it showed on poll 1.
        var planner = RunnerPlanner()
        let api = stubbedAPI { r in
            let p = r.urlPath
            if p.hasSuffix("/actions/runs") { return (200, [:], #"{"workflow_runs":[{"id":7,"status":"queued"}]}"#) }
            if p.hasSuffix("/jobs") {
                return (200, [:], #"{"jobs":[{"id":1,"name":"j","status":"queued","labels":["self-hosted","noodle"],"html_url":"u"}]}"#)
            }
            return (200, [:], #"{"runners":[{"name":"noodle-linux-aa","status":"online","busy":true}]}"#)
        }
        func poll() async throws -> Int {
            let queued = try await api.queuedJobs("o/r").count
            let idle = try await api.idleRunnerNames("o/r")
            return planner.startCount(key: "o/r|linux", queued: queued, covered: idle.count, alive: 1, kind: .linux)
        }
        #expect(try await poll() == 0)  // first sight of the shortfall waits one poll
        // The job leaves the queue before the next poll: nothing starts, and the memory resets.
        #expect(planner.startCount(key: "o/r|linux", queued: 0, covered: 0, alive: 1, kind: .linux) == 0)
        #expect(try await poll() == 0)
        #expect(try await poll() == 1)  // still queued and uncovered on two polls in a row: a real shortfall
    }
}
