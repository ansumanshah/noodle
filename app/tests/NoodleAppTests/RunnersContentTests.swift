import SwiftUI
import Testing
@testable import NoodleApp

/// The Runners pages with the demo repos and jobs, read from the view tree.
@MainActor @Suite struct RunnersContentTests {
    @Test func overview() async {
        let env = await Fixture.loaded()
        PageContentTests.page(RunnersPage(env: env), "runners-overview", route: .runners,
                              shows: ["Running 1 job", "Holding new jobs", "Running now", "acme/web: lint",
                                      "Queued on GitHub", "acme/ios-app", "New starts on hold",
                                      "runs-on: [self-hosted, noodle]", "noodle-macos"])
    }

    @Test func repos() async {
        let env = await Fixture.loaded()
        PageContentTests.page(RunnerReposPage(env: env), "runners-repos", route: .runnerRepos,
                              shows: ["acme/docs", "acme/legacy-api", "Public allowed", "Private only", "macOS runs as you", "Paused",
                                      "Resume", "Pause", "Check Workflows", "Remove", "Linux + macOS"])
    }

    @Test func jobs() async {
        let env = await Fixture.loaded()
        PageContentTests.page(RunnerJobsPage(env: env), "runners-jobs", route: .runnerJobs,
                              shows: ["acme/web", "build-ios", "deploy-preview"])  // the job log loads in a .task
    }

    @Test func caches() async {
        let env = await Fixture.loaded()
        PageContentTests.page(RunnerCachesPage(env: env), "runners-caches", route: .runnerCaches,
                              shows: [])  // sizes load in a .task; RenderTests draws the page
    }
}
