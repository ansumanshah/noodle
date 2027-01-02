import AppKit
import SwiftUI
import Testing
@testable import NoodleApp
import NoodleRunners

/// Every suite that draws pixels sits in here, so they run one at a time (renders share the process appearance) and
/// `swift test --skip RenderTests` (`just test-app-fast`) leaves them all out. PNGs land in `app/.build/render/`.
@MainActor @Suite(.serialized) struct RenderTests {}

extension RenderTests {
    /// Every page draws something with the demo daemon: no page renders blank. What it shows is `PageContentTests`.
    @MainActor @Suite struct PageRenderTests {
        typealias Page = (name: String, size: CGSize, route: Route?, view: @MainActor @Sendable (AppEnvironment) -> AnyView)

        nonisolated private static let pane = CGSize(width: 400, height: 640)
        nonisolated private static let settings = CGSize(width: 620, height: 460)
        nonisolated private static func models(_ state: ModelsPageStore.DemoState, _ tab: Route) -> @MainActor @Sendable (AppEnvironment) -> AnyView {
            { _ in AnyView(ModelsPage(store: ModelsPageStore(demo: true, demoState: state), section: tab, libraryFilter: .all, inlineHeader: true)) }
        }

        nonisolated static let pages: [Page] = [
            ("image-info", pane, .images, { AnyView(PageContentTests.inspector($0, .info)) }),
            ("image-layers", pane, .images, { AnyView(PageContentTests.inspector($0, .layers)) }),
            ("image-security", pane, .images, { AnyView(PageContentTests.inspector($0, .security)) }),
            ("image-pull-panel", pane, .images, { AnyView(ImagePullPanel(env: $0) {}) }),
            ("settings-docker", CGSize(width: 710, height: 1000), nil, { AnyView(DockerSettings(env: $0)) }),
            ("settings-import", CGSize(width: 710, height: 480), nil, { AnyView(ImportSettings(env: $0)) }),
            ("settings-diagnostics", CGSize(width: 710, height: 480), nil, { AnyView(DiagnosticsSettings(env: $0)) }),
            ("settings-models", CGSize(width: 710, height: 900), nil, { AnyView(ModelSettings(env: $0)) }),
            ("settings-resources", settings, nil, { AnyView(ResourcesSettings(env: $0)) }),
            ("settings-sharing", settings, nil, { AnyView(SharingSettings(env: $0)) }),
            ("settings-appearance", settings, nil, { _ in AnyView(AppearanceSettings()) }),
            ("settings-network", CGSize(width: 620, height: 900), nil, { AnyView(SettingsNetworkSections(env: $0)) }),
            ("settings-updates", settings, nil, { AnyView(UpdatesSettings(env: $0)) }),
            ("settings-privacy", CGSize(width: 710, height: 640), nil, { AnyView(SettingsContentTests.managed($0)) }),
            ("setup-sheet", CGSize(width: 480, height: 360), nil, { AnyView(SetupSheet(env: $0)) }),
            ("kubernetes", CGSize(width: 900, height: 900), .kubernetes, { _ in AnyView(KubernetesPage(store: KubernetesStore())) }),
            ("machines", CGSize(width: 900, height: 560), .machines, { AnyView(MachinesPage(env: $0)) }),
            ("compose", CGSize(width: 900, height: 560), .compose, { env in
                env.nav.selectedProject = "shop"
                return AnyView(ComposePage(env: env))
            }),
            ("builds", CGSize(width: 900, height: 560), .builds, { AnyView(BuildsPage(env: $0)) }),
            ("images", CGSize(width: 900, height: 560), .images, { AnyView(ImagesPage(env: $0)) }),
            ("volumes", CGSize(width: 900, height: 560), .volumes, { AnyView(VolumesPage(env: $0)) }),
            ("networks", CGSize(width: 900, height: 560), .networks, { AnyView(NetworksPage(env: $0)) }),
            ("runners-repos", CGSize(width: 900, height: 560), .runnerRepos, { AnyView(RunnerReposPage(env: $0)) }),
            ("runners-jobs", CGSize(width: 900, height: 560), .runnerJobs, { AnyView(RunnerJobsPage(env: $0)) }),
            ("github-runs", CGSize(width: 900, height: 560), .githubRuns, { _ in AnyView(GitHubRunsPage(store: DemoGitHubRuns.store())) }),
            ("argo", CGSize(width: 900, height: 560), .argo, { _ in AnyView(ArgoPage(store: DemoArgo.store())) }),
            ("jenkins", CGSize(width: 900, height: 560), .jenkins, { _ in AnyView(JenkinsPage(store: DemoJenkins.store())) }),
            ("runners-caches", CGSize(width: 900, height: 560), .runnerCaches, { AnyView(RunnerCachesPage(env: $0)) }),
            ("models-installed", CGSize(width: 920, height: 680), .chat, models(.installed, .chat)),
            ("models-library", CGSize(width: 920, height: 680), .library, models(.installed, .library)),
            ("models-connections", CGSize(width: 920, height: 920), .connections, models(.running, .connections)),
            ("models-create", CGSize(width: 920, height: 680), .create, models(.installed, .create)),
            ("models-first-run", CGSize(width: 920, height: 680), .chat, models(.firstRun, .chat)),
            ("models-downloading", CGSize(width: 920, height: 680), .chat, models(.downloading, .chat)),
            ("container-without-shell", pane, .containers, { env in
                AnyView(RunTab(env: env, container: DebugShellAppTests.container, model: RunModel(withoutShell: DebugShellAppTests.container.id)))
            }),
            ("terminal", CGSize(width: 900, height: 260), nil, { env in
                let workspace = TerminalWorkspace(socketPath: env.paths.socket.path, docker: URL(fileURLWithPath: "/usr/bin/docker"), demo: true)
                workspace.open()
                return AnyView(TerminalPanel(workspace: workspace))
            }),
        ]

        @Test(arguments: pages.indices) func pageIsNotBlank(_ index: Int) async {
            let page = Self.pages[index]
            let env = await Fixture.loaded()
            if let route = page.route { env.nav.route = route }
            let styled = page.view(env).environment(\.productTone, page.route?.tone ?? WorkspaceStyle.runners).buttonStyle(.neutralAction)
            let compositeAppKit = !page.name.hasPrefix("models-")
            let r = await RenderHarness.render(styled, name: page.name, size: page.size, compositeAppKitControls: compositeAppKit)
            #expect(r.inkRatio > 0.02, "\(page.name) rendered blank: \(r.png.path)")
        }

        /// The Compose project view: the service graph, then the services' logs interleaved and side by side.
        @Test(arguments: ["graph", "logs", "columns"], [false, true]) func composeProjectViewDraws(_ view: String, dark: Bool) async {
            let env = await Fixture.loaded()
            env.nav.route = .compose
            env.nav.selectedProject = "shop"
            guard let project = ComposeProjects.group(env.containers.items).first(where: { $0.name == "shop" }) else {
                Issue.record("the demo has no shop project"); return
            }
            let content = Group {
                if view == "graph" { ComposeGraphView(env: env, project: project) }
                else { LogsTab(env: env, project: project, sideBySide: view == "columns") }
            }
            let r = await RenderHarness.render(content.environment(\.productTone, WorkspaceStyle.containers).buttonStyle(.neutralAction),
                                               name: "compose-\(view)", size: CGSize(width: 900, height: 520), dark: dark)
            #expect(r.inkRatio > 0.02, "compose-\(view) rendered blank: \(r.png.path)")
            guard view == "graph" else { return }
            let tint = RenderHarness.tint(r.image)
            #expect(tint.red > 200 && tint.green > 100, "compose graph needs red stops and the stopped worker's green start: \(tint)")
        }

        /// Only the last service has a red Stop button. It must be visible without panning right.
        @Test(arguments: [CGSize(width: 728, height: 430), CGSize(width: 260, height: 920)])
        func composeChainFitsPane(size: CGSize) async throws {
            let env = await Fixture.loaded()
            let names = ["storage", "runtime", "init", "api", "web"]
            let items = names.enumerated().map { index, name in
                ContainerSummary(id: name, names: ["/" + name], image: "example/" + name,
                                 state: name == "web" ? "running" : "exited", status: name == "web" ? "Up 10 minutes" : "Exited (0)",
                                 created: 0, labels: [
                                     "com.docker.compose.project": "shop", "com.docker.compose.service": name,
                                     "com.docker.compose.depends_on": index == 0 ? "" : names[index - 1] + ":service_started:false",
                                 ])
            }
            let project = try #require(ComposeProjects.group(items).first)
            let view = ComposeGraphView(env: env, project: project).buttonStyle(.neutralAction)
            let result = await RenderHarness.render(view, name: "compose-chain-\(Int(size.width))", size: size, dark: true)
            let tint = RenderHarness.tint(result.image)
            #expect(tint.red > 200, "Last service's Stop button is offscreen: \(result.png.path)")
        }

        /// The composer's stats line with sample metrics.
        @Test func chatStatsFooterIsNotBlank() async {
            let metrics = ModelGenerationMetrics(timeToFirstToken: 0.5, elapsed: 4.5, outputTokens: 200, cachedTokens: 3000, promptTokens: 3100)
            let view = ModelChatStatsFooter(metrics: metrics, modelName: "Qwen 3.5 4B", streaming: false, contextLimit: 32_000).padding()
            let r = await RenderHarness.render(view, name: "models-chat-stats-footer", size: CGSize(width: 620, height: 60))
            #expect(r.inkRatio > 0.005, "footer rendered blank: \(r.png.path)")
        }

        /// A search with no match draws the chips and a short message, so less ink than a full page. The words are checked in `PageContentTests`.
        @Test func machinesSearchWithNoMatchesIsNotBlank() async {
            let env = await Fixture.loaded()
            env.nav.route = .machines
            await env.sync.refreshNow()
            env.nav.search = "zzzz-none"
            let r = await RenderHarness.render(MachinesPage(env: env), name: "machines-no-match")
            #expect(r.inkRatio > 0.01, "machines-no-match rendered blank: \(r.png.path)")
        }

        /// Start is green, stop is red, on real container rows.
        @Test func containerRowsDrawGreenStartAndRedStop() async {
            let env = await Fixture.loaded()
            env.nav.route = .containers
            env.nav.open(container: env.containers.items.first { $0.name == "shop-api-1" }?.id ?? "")
            let r = await RenderHarness.render(ContainersPage(env: env).environment(\.productTone, WorkspaceStyle.containers),
                                               name: "containers-detail", size: CGSize(width: 1200, height: 640))
            let tint = RenderHarness.tint(r.image)
            #expect(r.inkRatio > 0.02, "containers-detail rendered blank: \(r.png.path)")
            #expect(tint.red > 200, "containers-detail: running rows need a red stop control (\(tint.red) red pixels): \(r.png.path)")
            #expect(tint.green > 200, "containers-detail: stopped rows need a green start control (\(tint.green) green pixels): \(r.png.path)")
        }

        @Test func githubFailedStepOpensAtError() async throws {
            let store = DemoGitHubRuns.store()
            let run = try #require(store.runs?.first)
            let job = try #require(store.jobs?.jobs.first { $0.result == .failed })
            let log = try await store.outside.log(run.repo, job)
            let offset = try #require(log.failure)
            #expect((log.text as NSString).substring(from: offset).hasPrefix("##[error]"))
            #expect(log.offsets[2] == offset)
            #expect(log.offsets[3] ?? 0 > offset)
            try await verifyLogScroll()
            let detail = GitHubJobDetail(repo: run.repo, job: job, visible: true, load: store.outside.log) {}
            let result = await RenderHarness.render(detail.environment(\.productTone, WorkspaceStyle.runners),
                                                    name: "runner-timeline", size: CGSize(width: 610, height: 420), dark: true,
                                                    compositeAppKitControls: false)
            #expect(result.inkRatio > 0.01)
            #expect(RenderHarness.tint(result.image).red > 25)
        }

        /// Check the actual scroll position, including a jump back to a step above the visible area.
        private func verifyLogScroll() async throws {
            let prefix = String(repeating: "Build output\n", count: 150)
            let text = prefix + "Build failed\n" + String(repeating: "Cleanup\n", count: 30)
            let host = NSHostingView(rootView: RunnerLogView(text: text, jump: prefix.utf16.count))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 280),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            func viewer(_ view: NSView) -> NSTextView? {
                if let found = view as? NSTextView { return found }
                for child in view.subviews { if let found = viewer(child) { return found } }
                return nil
            }
            func settle() async throws {
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            try await settle()
            let log = try #require(viewer(host))
            #expect(log.visibleRect.minY > 0)
            #expect(log.textStorage?.attribute(.backgroundColor, at: prefix.utf16.count, effectiveRange: nil) != nil)
            host.rootView = RunnerLogView(text: text, jump: 0, request: 1)
            try await settle()
            #expect(log.visibleRect.minY == 0)
        }

        /// A job that ends while the page is open must look the same as on a page opened afterwards, not stay "Live log".
        @Test func finishedJobLeavesTheLiveRows() async throws {
            let size = CGSize(width: 320, height: 200)
            func window(_ jobs: ShownJobs) -> NSWindow {
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .aqua)
                window.contentView = NSHostingView(rootView: ShownJobList(jobs: jobs))
                window.setContentSize(size)
                return window
            }
            func picture(_ window: NSWindow, _ name: String) async throws -> Data {
                let host = try #require(window.contentView as? NSHostingView<ShownJobList>)
                try await Task.sleep(for: .milliseconds(400))
                let rep = RenderHarness.capture(host, size: size, dark: false, compositeAppKitControls: false, scale: 1)
                try rep.representation(using: .png, properties: [:])?.write(to: RenderHarness.outputDir.appendingPathComponent("jobs-\(name).png"))
                return rep.bitmapBytes
            }
            try FileManager.default.createDirectory(at: RenderHarness.outputDir, withIntermediateDirectories: true)
            let jobs = ShownJobs(), page = window(jobs)
            defer { page.close() }
            let before = try await picture(page, "live")
            jobs.done = jobs.live.map {
                RunnerJobRecord(repo: $0.repo, name: "unit tests", url: "", conclusion: "success", at: .now.addingTimeInterval(-3_600),
                                kind: .macos, seconds: 94, log: $0.id)
            }
            jobs.live = []
            let reopened = window(jobs)
            defer { reopened.close() }
            let fresh = try await picture(reopened, "reopened")
            // A busy Mac can take a while to redraw, so look again until the page matches.
            var after = try await picture(page, "ended")
            let deadline = ContinuousClock.now + .seconds(5)
            while RenderHarness.changedPixels(after, fresh) >= 50, ContinuousClock.now < deadline { after = try await picture(page, "ended") }
            #expect(RenderHarness.changedPixels(before, fresh) > 300)
            #expect(RenderHarness.changedPixels(after, fresh) < 50, "the finished jobs still show their live rows")
        }

        @Test func failedRunnerJobAtNarrowWidth() async {
            let env = await Fixture.loaded()
            env.nav.route = .runnerJobs
            env.nav.search = "deploy-preview"
            let result = await RenderHarness.render(RunnerJobsPage(env: env).environment(\.productTone, WorkspaceStyle.runners),
                                                    name: "runner-job-failure", size: CGSize(width: 740, height: 460), dark: true,
                                                    compositeAppKitControls: false)
            #expect(result.inkRatio > 0.01)
            #expect(RenderHarness.tint(result.image).red > 25)
        }

        /// The demo switch is on: it must draw green even though the offscreen window is never key.
        @Test(arguments: [false, true]) func runnersSwitchStaysGreen(dark: Bool) async {
            let env = await Fixture.loaded()
            env.nav.route = .runners
            let r = await RenderHarness.render(RunnersPage(env: env).environment(\.productTone, WorkspaceStyle.runners),
                                               name: "runners-overview", dark: dark)
            #expect(r.inkRatio > 0.02, "runners-overview rendered blank: \(r.png.path)")
            let green = RenderHarness.tint(r.image).green
            #expect(green > 400, "runners-overview: the on switch must stay green (\(green) green pixels): \(r.png.path)")
        }
    }
}

/// The Jobs list with data a test can change while it is shown.
@MainActor @Observable private final class ShownJobs {
    var live = [RunnerRows.Live(name: "noodle-macos-1", repo: "acme/web"), .init(name: "noodle-macos-2", repo: "acme/web")]
    var done: [RunnerJobRecord] = []
}

private struct ShownJobList: View {
    let jobs: ShownJobs
    @State private var selectedID: String?
    var body: some View { ScrollView { RunnerJobList(live: jobs.live, done: jobs.done, selectedID: $selectedID) }.environment(\.productTone, WorkspaceStyle.runners) }
}
