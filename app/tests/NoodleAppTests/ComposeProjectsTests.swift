import Foundation
import Testing
@testable import NoodleApp

@Suite struct ComposeProjectsTests {
    @MainActor @Test func anOpenProjectUsesTheWholePage() async {
        let env = await Fixture.loaded()
        env.nav.route = .compose
        env.nav.selectedProject = "shop"
        ViewText(ComposePage(env: env), "Open project").expect(shows: ["shop", "4 of 5 running", "Services"], hides: ["blog"])
        env.nav.search = "blog"
        ViewText(ComposePage(env: env), "A search brings the list back").expect(shows: ["blog", "0 of 2 running"], hides: ["Services"])
        env.nav.search = ""
        env.containers.apply(env.containers.items.filter { $0.project == "shop" })
        ViewText(ComposePage(env: env), "Single project").expect(shows: ["shop", "4 of 5 running", "Services"], hides: ["blog"])
        env.nav.selectedProject = nil
        ViewText(ComposePage(env: env), "Back to projects").expect(shows: ["shop", "4 of 5 running"], hides: ["Services"])
    }

    private func c(_ id: String, project: String?, extra: [String: String] = [:], state: String = "running") -> ContainerSummary {
        var labels = extra
        if let project { labels["com.docker.compose.project"] = project }
        return ContainerSummary(id: id, names: ["/" + id], image: "img", state: state, status: "", created: 0, labels: labels)
    }

    @Test func groupsByProjectAndSkipsAppsAndLooseContainers() {
        let dir = ["com.docker.compose.project.working_dir": "/Users/a/shop",
                   "com.docker.compose.project.config_files": "/Users/a/shop/compose.yaml,/Users/a/shop/override.yaml"]
        let projects = ComposeProjects.group([
            c("1", project: "shop", extra: dir), c("2", project: "shop", state: "exited"),
            c("3", project: "noodle-app-n8n"), c("4", project: nil), c("5", project: "blog"),
        ])
        #expect(projects.map(\.name) == ["blog", "shop"])
        let shop = projects[1]
        #expect(shop.containers.count == 2 && shop.runningCount == 1)
        #expect(shop.directory == "/Users/a/shop")
        #expect(shop.configFiles == ["/Users/a/shop/compose.yaml", "/Users/a/shop/override.yaml"])
    }

    @Test func aProjectIsGreenOnlyWhenEverythingRuns() {
        func health(_ containers: [ContainerSummary]) -> ComposeProjectInfo.Health { ComposeProjects.group(containers)[0].health }
        var crashed = c("2", project: "shop", state: "exited"); crashed.status = "Exited (1) 4 minutes ago"
        var stopped = crashed; stopped.status = "Exited (0) 4 minutes ago"
        #expect(health([c("1", project: "shop")]) == .running)
        #expect(health([c("1", project: "shop"), crashed]) == .failing)
        #expect(health([c("1", project: "shop"), stopped]) == .partial)
        #expect(health([stopped]) == .partial)
    }

    @Test func missingWorkingDirIsNilAndFilesAreEmpty() {
        let blog = ComposeProjects.group([c("5", project: "blog")])[0]
        #expect(blog.directory == nil && blog.configFiles.isEmpty && !blog.canRunFromFiles)
    }

    @Test func argumentsForEveryActionKeepSpacedPathsWhole() {
        let project = ComposeProjectInfo(
            name: "shop", directory: "/Users/a/My Shop", configFiles: ["/Users/a/My Shop/compose.yaml", "/Users/a/My Shop/dev override.yaml"],
            containers: [])
        let head = ["--progress", "plain", "-p", "shop", "--project-directory", "/Users/a/My Shop",
                    "-f", "/Users/a/My Shop/compose.yaml", "-f", "/Users/a/My Shop/dev override.yaml"]
        #expect(ComposeProjects.arguments(.up, for: project) == head + ["up", "-d"])
        let byName = ["--progress", "plain", "-p", "shop"]
        #expect(ComposeProjects.arguments(.down(removeVolumes: false), for: project) == byName + ["down"])
        #expect(ComposeProjects.arguments(.down(removeVolumes: true), for: project) == byName + ["down", "--volumes"])
        #expect(ComposeProjects.arguments(.restart, for: project) == byName + ["restart"])
        #expect(ComposeProjects.arguments(.pull, for: project) == head + ["pull"])
    }

    @Test func argumentsWithoutLabelsOmitTheFlags() {
        let project = ComposeProjectInfo(name: "blog", directory: nil, configFiles: [], containers: [])
        #expect(ComposeProjects.arguments(.restart, for: project) == ["--progress", "plain", "-p", "blog", "restart"])
    }
}

@Suite struct ComposeGraphTests {
    private func c(_ id: String, service: String, needs: String = "", state: String = "running") -> ContainerSummary {
        ContainerSummary(id: id, names: ["/" + id], image: "img", state: state, status: "", created: 0, labels: [
            "com.docker.compose.project": "shop", "com.docker.compose.service": service, "com.docker.compose.depends_on": needs,
        ])
    }

    @Test func columnsFollowTheDeepestDependencyAndUnknownServicesAreIgnored() {
        let graph = ComposeGraph([
            c("web", service: "web", needs: "api:service_started:false"),
            c("api", service: "api", needs: "db:service_healthy:true,cache:service_started:false,gone:service_started:false"),
            c("db", service: "db"), c("cache", service: "cache"),
        ])
        #expect(graph.columns.map { $0.map(\.name) } == [["cache", "db"], ["api"], ["web"]])
        #expect(graph.edges == [.init(from: "cache", to: "api"), .init(from: "db", to: "api"), .init(from: "api", to: "web")])
    }

    @Test func aCycleStillPlacesEveryService() {
        let graph = ComposeGraph([c("a", service: "a", needs: "b:x:false"), c("b", service: "b", needs: "a:x:false")])
        #expect(graph.columns.flatMap { $0 }.map(\.name).sorted() == ["a", "b"])
    }

    @Test func replicasShareOneServiceAndNetworksDecodeFromTheList() throws {
        let graph = ComposeGraph([c("w1", service: "w"), c("w2", service: "w", state: "exited")])
        #expect(graph.columns[0][0].containers.count == 2 && graph.columns[0][0].runningCount == 1)
        let json = #"{"Id":"x","NetworkSettings":{"Networks":{"shop_front":{},"shop_back":{}}}}"#
        let decoded = try JSONDecoder().decode(ContainerSummary.self, from: Data(json.utf8))
        #expect(decoded.networks == ["shop_back", "shop_front"])
        #expect(ComposeGraph.shortNetwork("shop_back", project: "shop") == "back")
    }
}
