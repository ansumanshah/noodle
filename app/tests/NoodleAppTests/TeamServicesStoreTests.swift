import Foundation
import NoodleCore
import NoodleRunners
import Testing
@testable import NoodleApp

@MainActor @Suite struct TeamServicesStoreTests {
    private nonisolated static func repo(_ text: String) throws -> GitHubRepo { try #require(GitHubRepo(text)) }
    private nonisolated static func run(_ repo: GitHubRepo, _ id: Int, _ ago: Double) -> GitHubRun {
        GitHubRun(repo: repo, runID: id, number: id, workflow: "Tests", title: "", branch: "main", result: .passed, started: Date(timeIntervalSince1970: 1000 - ago), seconds: 1)
    }

    @Test func pickedReposAreKeptAndTheirRunsMixed() async throws {
        let shop = try Self.repo("example/shop"), api = try Self.repo("github.example.com/team/api")
        nonisolated(unsafe) var kept: [String] = []
        let saved = GitHubRunsStore.Saved(load: { kept }, save: { kept = $0 })
        let outside = GitHubRunsStore.Outside(runs: { $0 == shop ? [Self.run($0, 1, 10), Self.run($0, 2, 30)] : [Self.run($0, 3, 20)] }, jobs: { _ in [] }, repos: { [] })
        let store = GitHubRunsStore(saved: saved, outside: outside)
        #expect(store.runs == nil)
        try await store.follow([shop, api])
        #expect(store.runs?.map(\.runID) == [1, 3, 2])
        #expect(Set(kept) == ["example/shop", "github.example.com/team/api"])
        #expect(Set(GitHubRunsStore(saved: saved, outside: outside).repos) == [shop, api])
        try await store.follow([api])
        #expect(store.runs?.map(\.runID) == [3] && kept == ["github.example.com/team/api"])
    }

    @Test func aFullListCanStillSwapOneRepo() async throws {
        let all = try (0...GitHubRunsStore.mostRepos).map { try Self.repo("example/r\($0)") }
        let store = GitHubRunsStore(saved: .init(load: { [] }, save: { _ in }), outside: .init(runs: { [Self.run($0, 1, 0)] }, jobs: { _ in [] }, repos: { [] }))
        try await store.follow(Set(all.dropLast()))
        try await store.follow(Set(all.dropFirst()))
        #expect(Set(store.repos) == Set(all.dropFirst()) && store.runs?.count == GitHubRunsStore.mostRepos)
        await #expect(throws: ServiceProblem.self) { try await store.follow(Set(all)) }
    }

    @Test func oneRepoThatFailsDoesNotHideTheOthers() async throws {
        let shop = try Self.repo("example/shop"), api = try Self.repo("github.example.com/team/api")
        nonisolated(unsafe) var isBroken = true
        let store = GitHubRunsStore(saved: .init(load: { [] }, save: { _ in }), outside: .init(runs: { repo in
            if isBroken, repo == api { throw ServiceProblem("gone") }
            return [Self.run(repo, 1, 0)]
        }, jobs: { _ in throw ServiceProblem("no jobs") }, repos: { [] }))
        await #expect(throws: ServiceProblem("gone")) { try await store.follow([shop, api]) }
        #expect(store.repos.isEmpty)
        isBroken = false
        try await store.follow([shop, api])
        isBroken = true
        await store.refresh()
        #expect(store.runs?.count == 2 && store.problem == ServiceProblem("gone"))
        isBroken = false
        await store.refresh()
        #expect(store.problem == nil)
        await store.loadJobs(Self.run(shop, 1, 0))
        #expect(store.jobs?.problem == "no jobs")
    }

    @Test func aFailedRefreshKeepsTheJobsOnScreen() async throws {
        let shop = try Self.repo("example/shop"), job = GitHubRunJob(id: 7, name: "build", result: .running, seconds: nil)
        nonisolated(unsafe) var isBroken = false
        let store = GitHubRunsStore(saved: .init(load: { [] }, save: { _ in }), outside: .init(runs: { _ in [] }, jobs: { _ in
            if isBroken { throw ServiceProblem("offline") }
            return [job]
        }, repos: { [] }))
        await store.loadJobs(Self.run(shop, 1, 0))
        isBroken = true
        await store.loadJobs(Self.run(shop, 1, 0))
        #expect(store.jobs?.jobs == [job] && store.jobs?.problem == "offline")
        await store.loadJobs(Self.run(shop, 2, 0))
        #expect(store.jobs?.jobs.isEmpty == true)
    }

    @Test func argoIsSavedOnlyOnceItAnswers() async throws {
        let secrets = ToolServerSecrets.memory(), app = ArgoApp(namespace: "argocd", name: "web", sync: "Synced", health: "Healthy")
        let store = ArgoStore(secrets: secrets) { if $0.token != "good" { throw ServiceProblem("no", needsSignIn: true) }; return [app] }
        await #expect(throws: ServiceProblem.self) { try await store.connect("argocd.example.com", token: "bad") }
        #expect(store.server == nil && ArgoStore(secrets: secrets).server == nil)
        try await store.connect("argocd.example.com", token: "good")
        #expect(store.apps == [app] && ArgoStore(secrets: secrets).server?.token == "good")
        try store.disconnect()
        #expect(store.apps == nil && ArgoStore(secrets: secrets).server == nil)
    }
}
