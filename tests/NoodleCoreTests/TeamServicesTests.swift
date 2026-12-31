import Foundation
import NoodleCore
import Testing
@testable import NoodleRunners

/// Services a team already runs: Argo CD and GitHub Actions.
@Suite(.serialized) struct TeamServicesTests {
    private final class Stub: URLProtocol {
        nonisolated(unsafe) static var answer: (URLRequest) -> (status: Int, headers: [String: String], body: String) = { _ in (200, [:], "") }
        nonisolated(unsafe) static var asked: [URLRequest] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.asked.append(request)
            let made = Self.answer(request)
            guard sendResponse(status: made.status, headers: made.headers) else { return }
            client?.urlProtocol(self, didLoad: Data(made.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
    private func session(_ answer: @escaping (URLRequest) -> (status: Int, headers: [String: String], body: String)) -> URLSession {
        (Stub.asked, Stub.answer) = ([], answer)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }

    // MARK: Argo CD

    @Test func argoApplicationsAreReadWithTheToken() async throws {
        let server = try ArgoServer("argocd.example.com/argo-cd/", token: " abc \n")
        let client = ArgoClient(server, session: session { _ in
            (200, [:], #"{"items":[{"metadata":{"name":"web","namespace":"argocd"},"status":{"sync":{"status":"OutOfSync"},"health":{"status":"Healthy"}}}]}"#)
        })
        let apps = try await client.apps()
        #expect(apps == [ArgoApp(namespace: "argocd", name: "web", sync: "OutOfSync", health: "Healthy")])
        #expect(server.page(apps[0]).absoluteString == "https://argocd.example.com/argo-cd/applications/argocd/web")
        #expect(Stub.asked.map(\.url?.absoluteString) == ["https://argocd.example.com/argo-cd/api/v1/applications"])
        #expect(Stub.asked[0].value(forHTTPHeaderField: "Authorization") == "Bearer abc" && Stub.asked[0].httpMethod == "GET")
        Stub.answer = { _ in (200, [:], #"{"items":null}"#) }
        #expect(try await client.apps().isEmpty)
    }

    @Test(arguments: [(401, true), (403, true), (404, false), (302, false), (500, false)]) func argoSaysWhyItCannotBeRead(_ status: Int, _ needsSignIn: Bool) async throws {
        let client = ArgoClient(try ArgoServer("https://argocd.example.com", token: "secret"), session: session { _ in (status, [:], "") })
        let problem = await #expect(throws: ServiceProblem.self) { try await client.apps() }
        #expect(problem?.needsSignIn == needsSignIn && problem?.localizedDescription.contains("secret") == false)
        // Only a token Argo CD knows and refuses stops the page from asking again.
        #expect(problem?.isFinal == (status == 401))
    }

    @Test func aCompanyAddressWithoutHttpsSaysWhatToAskFor() {
        let problem = #expect(throws: ServiceProblem.self) { try JenkinsServer("http://jenkins.example.com") }
        #expect(problem?.localizedDescription.contains("jenkins.example.com is outside") == true)
        #expect(problem?.localizedDescription.contains("starts with https") == true)
        #expect(throws: ServiceProblem.self) { try ArgoServer("http://argocd.example.com") }
        #expect(throws: Never.self) { try ArgoServer("http://10.0.4.2:8080") }
        #expect(throws: Never.self) { try JenkinsServer("jenkins.example.com") }
    }

    // MARK: GitHub

    @Test(arguments: [
        ("owner/repo", "owner/repo"), ("https://github.com/owner/repo.git", "owner/repo"), ("git@github.com:owner/repo.git", "owner/repo"),
        ("https://www.github.com/owner/repo/actions", "owner/repo"), ("GitHub.Example.com/team/api", "github.example.com/team/api"),
        ("git@github.example.com:team/api.git", "github.example.com/team/api"), ("ssh://git@github.example.com/team/api", "github.example.com/team/api"),
    ]) func aRepoIsReadHoweverItIsWritten(_ text: String, _ id: String) { #expect(GitHubRepo(text)?.id == id && GitHubRepo(id)?.id == id) }

    @Test(arguments: ["", "repo", "owner/", "a b/c", "github.com/owner", "exa\nmple.com/a/b", "owner/../x"]) func whatIsNoRepoIsRefused(_ text: String) {
        #expect(GitHubRepo(text) == nil)
    }

    @Test func eachHostHasItsOwnAPIAndSignIn() async throws {
        let reader = GitHubRunsReader(session: session { _ in (200, [:], #"{"workflow_runs":[]}"#) }) { "token of " + $0 }
        for repo in ["owner/repo", "github.example.com/team/api", "corp.ghe.com/team/api"] { _ = try await reader.runs(try #require(GitHubRepo(repo))) }
        let bases = ["https://api.github.com/repos/owner/repo", "https://github.example.com/api/v3/repos/team/api", "https://api.corp.ghe.com/repos/team/api"]
        #expect(Stub.asked.map(\.url?.absoluteString) == bases.map { $0 + "/actions/runs?per_page=30" })
        #expect(Stub.asked.map { $0.value(forHTTPHeaderField: "Authorization") } == ["github.com", "github.example.com", "corp.ghe.com"].map { "Bearer token of " + $0 })
        #expect(Stub.asked.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func logLinksStayOnTheConfiguredRepository() throws {
        let repo = try #require(GitHubRepo("git.example.com:8443/owner/project"))
        let path = "/owner/project/actions/runs/12/job/34"
        #expect(repo.jobURL("https://git.example.com:8443" + path) != nil)
        #expect(repo.jobURL("https://git.example.com" + path) == nil)
        #expect(repo.jobURL("https://other.example.com:8443" + path) == nil)
        #expect(repo.jobURL("https://git.example.com:8443/other/project/actions/runs/12/job/34") == nil)
        #expect(repo.jobURL("file:///tmp/job") == nil)
    }

    @Test func selectedJobDownloadsJustItsOwnLog() async throws {
        let repo = try #require(GitHubRepo("owner/repo"))
        let job = GitHubRunJob(id: 42, name: "build", result: .failed, seconds: 3)
        let reader = GitHubRunsReader(session: session { request in
            guard request.url?.path == "/repos/owner/repo/actions/jobs/42/logs" else { return (404, [:], "") }
            return (200, [:], "2026-01-01T00:00:01Z ##[error]Build failed")
        }) { _ in nil }
        let log = try await reader.log(repo, job: job)
        #expect(log.failure == 0)
        #expect(log.text.hasPrefix("##[error]"))
    }

    @Test func runsAndJobsSayHowTheyEnded() async throws {
        let repo = try #require(GitHubRepo("owner/repo"))
        let jobs = #"""
            {"jobs":[{"id":1,"name":"test","status":"completed","conclusion":"failure","started_at":"2026-12-27T10:00:00Z","completed_at":"2026-12-27T10:01:00Z",
            "html_url":"https://github.com/owner/repo/actions/runs/9/job/1",
            "steps":[{"name":"Build","conclusion":"success"},{"name":"Run tests","conclusion":"failure"}]}]}
            """#
        let runs = #"""
            {"workflow_runs":[
            {"id":9,"run_number":3,"name":"Tests","display_title":"Fix it","head_branch":"main","status":"completed","conclusion":"timed_out",
             "run_started_at":"2026-12-27T10:00:00Z","updated_at":"2026-12-27T10:02:05Z","html_url":"https://github.com/owner/repo/actions/runs/9"},
            {"id":10,"run_number":4,"name":"Tests","status":"queued","created_at":"2026-12-27T10:00:00Z","html_url":"https://elsewhere.example.com/x"},
            {"id":11,"status":"in_progress"}]}
            """#
        let reader = GitHubRunsReader(session: session { (200, [:], $0.url?.path().hasSuffix("/jobs") == true ? jobs : runs) }) { _ in "t" }
        let found = try await reader.runs(repo)
        #expect(found.map(\.result) == [.failed, .waiting])
        #expect(found[0].seconds == 125 && found[0].title == "Fix it" && found[1].seconds == 0)
        #expect(found[0].url != nil && found[1].url == nil)
        let url = try #require(URL(string: "https://github.com/owner/repo/actions/runs/9/job/1"))
        #expect(try await reader.jobs(found[0]) == [GitHubRunJob(id: 1, name: "test", result: .failed, seconds: 60, failedStep: "Run tests", url: url)])
    }

    /// `NOODLE_GITHUB_LIVE=owner/repo` reads a public repo from GitHub itself, without a sign-in.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_GITHUB_LIVE"] != nil)) func aPublicRepoOnGitHubIsRead() async throws {
        let repo = try #require(GitHubRepo(ProcessInfo.processInfo.environment["NOODLE_GITHUB_LIVE"] ?? ""))
        let reader = GitHubRunsReader { _ in nil }
        let runs = try await reader.runs(repo)
        let newest = try #require(runs.first)
        #expect(newest.url != nil && !newest.workflow.isEmpty && !newest.branch.isEmpty)
        #expect(try await !reader.jobs(newest).isEmpty)
        // Asked again, the unchanged list comes from what is known.
        #expect(try await reader.runs(repo).map(\.id) == runs.map(\.id))
    }

    @Test func aRefusalSaysWhatHelps() async throws {
        let repo = try #require(GitHubRepo("github.example.com/team/api"))
        func said(_ status: Int, _ headers: [String: String] = [:], token: String? = "t") async -> ServiceProblem? {
            let reader = GitHubRunsReader(session: session { _ in (status, headers, "{}") }) { _ in token }
            return await #expect(throws: ServiceProblem.self) { try await reader.runs(repo) }
        }
        #expect(await said(401)?.needsSignIn == true)
        #expect(await said(404)?.localizedDescription == "github.example.com/team/api does not exist, or your sign-in may not read it.")
        #expect(await said(404, token: nil)?.localizedDescription.hasPrefix("There is no sign-in for github.example.com") == true)
        #expect(await said(403)?.localizedDescription.contains("repo scope") == true)
        #expect(await said(403, ["X-GitHub-SSO": "required; url=https://github.com/x"])?.localizedDescription.contains("single sign-on") == true)
        #expect(await said(403, ["Retry-After": "60"])?.localizedDescription.contains("limiting") == true)
    }

    @Test func aRefusedSignInIsNotSentAgainUntilItChanges() async throws {
        let repo = try #require(GitHubRepo("github.example.com/team/api"))
        nonisolated(unsafe) var token = "old", now = Date(timeIntervalSince1970: 0)
        let reader = GitHubRunsReader(session: session { $0.value(forHTTPHeaderField: "Authorization") == "Bearer old" ? (401, [:], "{}") : (200, [:], #"{"workflow_runs":[]}"#) }, token: { _ in token }, now: { now })
        // Many repos ask at once, and only one request carries the refused sign-in.
        await withTaskGroup(of: Void.self) { group in for _ in 0..<8 { group.addTask { _ = try? await reader.runs(repo) } } }
        for _ in 0..<3 { await #expect { try await reader.runs(repo) } throws: { ($0 as? ServiceProblem)?.needsSignIn == true } }
        #expect(Stub.asked.count == 1)
        // A gateway may have refused it by mistake.
        now = Date(timeIntervalSince1970: 16 * 60)
        _ = try? await reader.runs(repo)
        #expect(Stub.asked.count == 2)
        token = "new"
        #expect(try await reader.runs(repo).isEmpty)
    }

    @Test func aHostThatAsksForAPauseGetsIt() async throws {
        let repo = try #require(GitHubRepo("owner/repo")), other = try #require(GitHubRepo("github.example.com/team/api"))
        nonisolated(unsafe) var now = Date(timeIntervalSince1970: 0)
        let reader = GitHubRunsReader(session: session { $0.url?.host() == "api.github.com" ? (429, ["Retry-After": "90"], "{}") : (200, [:], #"{"workflow_runs":[]}"#) }, token: { _ in "t" }, now: { now })
        for (at, asked) in [(0.0, 1), (89, 1), (91, 2)] {
            now = Date(timeIntervalSince1970: at)
            await #expect(throws: ServiceProblem.self) { try await reader.runs(repo) }
            #expect(Stub.asked.count == asked)
        }
        #expect(try await reader.runs(other).isEmpty)
        // The pause was for asking without a sign-in.
        nonisolated(unsafe) var token: String?
        let anyone = GitHubRunsReader(session: session { $0.value(forHTTPHeaderField: "Authorization") == nil ? (429, ["Retry-After": "3000"], "{}") : (200, [:], #"{"workflow_runs":[]}"#) }, token: { _ in token }, now: { now })
        for _ in 0..<2 { await #expect(throws: ServiceProblem.self) { try await anyone.runs(repo) } }
        #expect(Stub.asked.count == 1)
        token = "t"
        #expect(try await anyone.runs(repo).isEmpty)
    }

    /// A server someone typed may answer without end.
    @Test func anAnswerThatIsTooLongIsNotKept() async throws {
        let repo = try #require(GitHubRepo("github.example.com/team/api"))
        let reader = GitHubRunsReader(session: session { _ in (200, ["Content-Length": String(1 << 30)], "{}") }) { _ in "t" }
        await #expect(throws: ServiceProblem.self) { try await reader.runs(repo) }
    }

    /// Someone signs in while the page is open.
    @Test func aNewSignInIsFoundWithoutStartingAgain() async throws {
        let repo = try #require(GitHubRepo("owner/repo"))
        nonisolated(unsafe) var token: String?
        let reader = GitHubRunsReader(session: session { $0.value(forHTTPHeaderField: "Authorization") == nil ? (404, [:], "{}") : (200, [:], #"{"workflow_runs":[]}"#) }) { _ in token }
        await #expect(throws: ServiceProblem.self) { try await reader.runs(repo) }
        token = "t"
        #expect(try await reader.runs(repo).isEmpty)
    }
}
