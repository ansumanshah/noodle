import SwiftUI
import Testing
@testable import NoodleApp

/// The whole window and the Overview, read from the view tree with the demo daemon.
@MainActor @Suite struct ShellContentTests {
    /// Every route names itself in the window, and the old Tools section is gone.
    @Test(arguments: Route.allCases) func windowShowsEveryRoute(_ route: Route) async {
        let env = await Fixture.loaded()
        env.nav.open(.route(route))
        ViewText(RootView(env: env), "shell-\(route.rawValue)").expect(shows: [route.title], hides: ["Tools"])
    }

    @Test func overviewWindow() async {
        let env = await Fixture.loaded()
        env.nav.route = .overview
        ViewText(RootView(env: env), "overview-window").expect(
            shows: ["Projects", "Ports", "Memory", "Disk", "Machines", "shop", "open-webui.localhost", "worker exited with code 1"],
            placeholders: true)
    }

    /// The page has no hero metrics, engine tile, VM state or CPU count. The window footer is not part of the page.
    @Test func overviewPageHasNoEngineTiles() async {
        let env = await Fixture.loaded()
        ViewText(OverviewPage(env: env), "overview-page").expect(shows: ["Projects"], hides: ["Engine", "Wake", "Docker 27", "CPU", "VM awake"],
                                                                  placeholders: true)
    }

    /// Three problems at once: a failed exit, a restart loop and an unhealthy container.
    @Test func overviewTrouble() async {
        let env = await Fixture.loaded()
        env.containers.apply(env.containers.items + OverviewFixtures.trouble)
        ViewText(OverviewPage(env: env), "overview-trouble").expect(shows: ["keeps restarting", "unhealthy"])
    }

    /// Nothing exists: Projects shows only the command.
    @Test func overviewEmpty() async {
        let env = await Fixture.loaded()
        env.containers.apply([])
        env.images.apply([])
        ViewText(OverviewPage(env: env), "overview-empty").expect(shows: ["run -d --name hello -p 8080:80 nginx"])
    }

    @Test func containerActionFailureIsVisibleOnOverview() async {
        let env = await Fixture.loaded()
        env.containers.actionError = "Port 5432 is already in use"
        ViewText(OverviewPage(env: env), "overview-action-error").expect(shows: ["Port 5432 is already in use"])
    }
}

enum OverviewFixtures {
    /// A restart loop and an unhealthy container, at a fixed age.
    static let trouble: [ContainerSummary] = {
        let now = Int(Date().timeIntervalSince1970)
        return [
            ContainerSummary(id: "f1" + String(repeating: "a", count: 62), names: ["/shop-cache-1"], image: "redis:7", state: "restarting",
                             status: "Restarting (1) 5 seconds ago", created: now - 600,
                             labels: ["com.docker.compose.project": "shop", "com.docker.compose.service": "cache"]),
            ContainerSummary(id: "f2" + String(repeating: "b", count: 62), names: ["/api-gateway"], image: "gateway:1", state: "running",
                             status: "Up 2 hours (unhealthy)", created: now - 7000),
        ]
    }()
}
