import Foundation
import NoodleCore
import NoodleRunners

enum DemoArgo {
    @MainActor static func store() -> ArgoStore {
        let store = ArgoStore(secrets: .memory(), demo: true) { _ in [] }
        if !DemoFlags.empty {
            store.showDemo([
                ArgoApp(namespace: "argocd", name: "checkout", sync: "Synced", health: "Degraded", source: "github.com/example/deploy · checkout", revision: "8c1f0d2",
                        problem: "Deployment \"checkout\" exceeded its progress deadline"),
                ArgoApp(namespace: "argocd", name: "web", sync: "OutOfSync", health: "Healthy", source: "github.com/example/deploy · web", revision: "41d07ae"),
                ArgoApp(namespace: "argocd", name: "search", sync: "Synced", health: "Healthy", source: "github.com/example/deploy · search", revision: "8c1f0d2"),
                ArgoApp(namespace: "argocd", name: "redis", sync: "Synced", health: "Healthy", source: "charts.example.com · redis", revision: "20.1.0"),
            ])
        }
        return store
    }
}

enum DemoGitHubRuns {
    @MainActor static func store() -> GitHubRunsStore {
        let store = GitHubRunsStore(saved: .init(load: { [] }, save: { _ in }), outside: .init(runs: { _ in [] }, jobs: { _ in [] }, repos: { [] }, log: { _, job in
            GitHubJobLog(job.result == .failed ? """
            2026-01-01T08:00:00Z Checking out source
            2026-01-01T08:00:15Z Starting browser tests
            2026-01-01T08:01:02Z Checkout: keep cart when signing in
            2026-01-01T08:01:03Z ##[error]Expected 2 items in the cart, found 0
            2026-01-01T08:02:40Z Closing browser
            """ : "Completed \(job.name)", steps: job.steps)
        }), demo: true)
        guard !DemoFlags.empty, let shop = GitHubRepo("example/shop"), let api = GitHubRepo("github.example.com/platform/api") else { return store }
        let now = Date.now
        func run(_ repo: GitHubRepo, _ id: Int, _ workflow: String, _ title: String, _ branch: String, _ result: BuildResult, _ ago: Double, _ seconds: Int) -> GitHubRun {
            GitHubRun(repo: repo, runID: id, number: id, workflow: workflow, title: title, branch: branch, result: result, started: now - ago, seconds: seconds, url: URL(string: "https://github.com"))
        }
        let start = Date(timeIntervalSince1970: 1_767_254_400)
        store.showDemo([
            run(shop, 512, "Tests", "Keep the cart when signing in", "cart-sign-in", .failed, 240, 191),
            run(shop, 511, "Deploy", "Show delivery times", "main", .running, 420, 420),
            run(api, 88, "Tests", "Faster order search", "main", .passed, 5400, 233),
            run(api, 87, "Nightly", "", "main", .passed, 32_000, 1260),
            run(shop, 510, "Tests", "Update dependencies", "deps", .stopped, 90_000, 31),
        ], jobs: [
            GitHubRunJob(id: 1, name: "lint", result: .passed, seconds: 28),
            GitHubRunJob(id: 2, name: "unit tests", result: .passed, seconds: 95),
            GitHubRunJob(id: 3, name: "browser tests", result: .failed, seconds: 163, failedStep: "Run checkout tests", steps: [
                GitHubStep(id: 1, name: "Checkout", result: .passed, start: start, end: start.addingTimeInterval(15)),
                GitHubStep(id: 2, name: "Run checkout tests", result: .failed, start: start.addingTimeInterval(15), end: start.addingTimeInterval(159)),
                GitHubStep(id: 3, name: "Cleanup", result: .passed, start: start.addingTimeInterval(160), end: start.addingTimeInterval(163)),
            ]),
        ])
        return store
    }
}
