import SwiftUI
import Testing
@testable import NoodleApp

/// What each page shows with the demo daemon, read from the view tree (see `ViewText`). Every test builds its own
/// environment, so they run in any order or alone. Pixels and colours live in `RenderTests`.
@MainActor @Suite struct PageContentTests {
    /// What DetailRouter and SettingsView put around a page: its product tone and the one button style.
    static func page(_ view: some View, _ name: String, route: Route? = nil, shows: [String], hides: [String] = [],
                     sourceLocation: SourceLocation = #_sourceLocation) {
        let styled = view.environment(\.productTone, route?.tone ?? WorkspaceStyle.runners).buttonStyle(.neutralAction)
        ViewText(styled, name, sourceLocation: sourceLocation)
            .expect(shows: shows, hides: hides, placeholders: true, sourceLocation: sourceLocation)
    }

    static func inspector(_ env: AppEnvironment, _ tab: ImageTab) -> ImageInspector {
        let image = ImageSummary(id: "sha256:8192a3b4c5d6", repoTags: ["alpine:3.22"], size: 8_400_000, created: 1_760_000_000, containers: 1)
        return ImageInspector(env: env, image: image, reference: "alpine:3.22", initialTab: tab) {}
    }

    @Test func imageInfo() async {
        let env = await Fixture.loaded()
        Self.page(Self.inspector(env, .info), "image-info", route: .images,
                  shows: ["alpine:3.22", "Info", "Layers", "Security", "Size", "Tags", "Containers", "Run Image"])
    }

    @Test func imageWithTwoVersions() async {
        let env = await Fixture.loaded()
        Self.page(ImageInspector(env: env, image: ImagePlatformTests.both, reference: "alpine:3.22") {}, "image-two-versions", route: .images,
                  shows: ["alpine:3.22", "Version", "ARM", "2 versions under this tag", "Run Image"])
    }

    @Test func imagePullPanel() {
        Self.page(ImagePullPanel(env: Fixture.env()) {}, "image-pull-panel", route: .images,
                  shows: ["Pull Image", "Search", "Image reference", "Pull"])
    }

    @Test func imageLayers() async {
        let env = await Fixture.loaded()
        Self.page(Self.inspector(env, .layers), "image-layers", route: .images, shows: ["alpine:3.22", "Layers"])  // layers load in a .task; RenderTests draws them
    }

    @Test func imageSecurity() async {
        let env = await Fixture.loaded()
        Self.page(Self.inspector(env, .security), "image-security", route: .images,
                  shows: ["Vulnerabilities", "Packages", "Clear Scan Database"])  // results load in a .task
    }

    @Test func kubernetes() {
        _ = Fixture.env()   // demo mode must be on before the store reads it
        let store = KubernetesStore()
        // The ports line shows the first four, then a count.
        Self.page(KubernetesPage(store: store), "kubernetes", route: .kubernetes, shows: ["API server", "6443", "8080", "17 more", "kubeconfig"])
        // Pod rows sit in a Table, which the view tree does not expose: check the rows the table is given.
        let pods = store.snapshot?.pods ?? []
        #expect(pods.contains { $0.namespace == "kube-system" && $0.name.hasPrefix("coredns") && $0.phase == "Running" },
                "kubernetes: no running kube-system coredns pod in \(pods.map(\.name))")
    }

    @Test func linuxMachines() async {
        let env = await Fixture.loaded()
        env.nav.route = .machines
        env.nav.selectedMachine = "dev"
        await env.sync.refreshNow()
        Self.page(MachinesPage(env: env), "machines", route: .machines,
                  shows: ["dev", "Ubuntu 24.04", "Open Shell", "noodle machine shell dev", "192.168.64.12", "Delete"])
    }

    @Test func machinesSearchWithNoMatches() async {
        let env = await Fixture.loaded()
        env.nav.route = .machines
        await env.sync.refreshNow()
        env.nav.search = "zzzz-none"
        let others = env.machines.items.map(\.name).filter { $0 != env.nav.selectedMachine }
        #expect(env.machines.items.count > 1, "the demo needs several machines for this check to mean anything")
        // Nothing of the selected machine stays behind the message: Return would open a shell in it.
        Self.page(MachinesPage(env: env), "machines-no-match", route: .machines, shows: ["No results for “zzzz-none”"], hides: others + ["Open Shell"])
    }

    @Test func builds() async {
        let env = await Fixture.loaded()
        // The page keeps its own store and loads it in a .task: check the demo records that store reads.
        let store = BuildsStore()
        await store.refresh(demo: env.demo)
        #expect(store.records.contains { $0.tags.contains("web:latest") }, "builds: \(store.records.map(\.tags))")
        Self.page(BuildsPage(env: env), "builds", route: .builds, shows: [])
    }

    @Test func containersDetail() async {
        let env = await Fixture.loaded()
        let api = env.containers.items.first { $0.name == "shop-api-1" }
        env.nav.open(container: api?.id ?? "")
        Self.page(ContainersPage(env: env), "containers-detail", route: .containers, shows: ["shop-api-1", "Info", "Logs"])
        let names = env.containers.items.map(\.name)
        #expect(names.contains("minio") && names.contains("scratch-alpine"), "containers: demo rows are \(names)")
    }

    /// Images, volumes and networks list their rows in a Table, which the view tree does not expose: check the rows.
    @Test func resourceRows() async {
        let env = await Fixture.loaded()
        let images = env.images.items.flatMap(\.repoTags).joined(separator: " ")
        for name in ["postgres", "redis", "mysql"] { #expect(images.contains(name), "images: no \(name) in \(images)") }
        let volumes = env.volumes.items.map(\.name)
        #expect(volumes.contains("shop_pgdata") && volumes.contains("minio-data"), "volumes: \(volumes)")
        let networks = env.networks.items
        #expect(networks.map(\.name).contains("bridge") && networks.map(\.name).contains("shop_default"), "networks: \(networks.map(\.name))")
        #expect(networks.contains { $0.subnet == "172.18.0.0/16" }, "networks: subnets \(networks.map { $0.subnet ?? "-" })")
        for (view, name) in [(AnyView(ImagesPage(env: env)), "images"), (AnyView(VolumesPage(env: env)), "volumes"),
                             (AnyView(NetworksPage(env: env)), "networks")] {
            Self.page(view, name, shows: [])
        }
    }

    @Test func terminalPanel() {
        let env = Fixture.env()
        let workspace = TerminalWorkspace(socketPath: env.paths.socket.path, docker: URL(fileURLWithPath: "/usr/bin/docker"), demo: true)
        workspace.open()
        defer { workspace.closePanel() }
        Self.page(TerminalPanel(workspace: workspace), "terminal", shows: ["Shell"])
    }

    @Test func setupSheet() {
        Self.page(SetupSheet(env: Fixture.env()), "setup-sheet", shows: ["Docker Tools", "Default Engine", "First Container"])
    }

    @Test func symbolsRender() {
        let symbols = ["square.grid.2x2", "shippingbox", "square.stack", "square.3.layers.3d", "externaldrive", "network",
                       "server.rack", "terminal", "text.alignleft", "doc.on.doc", "arrow.up.forward.square", "play.fill", "stop.fill",
                       "arrow.clockwise", "trash", "exclamationmark.triangle.fill", "checkmark.circle.fill", "xmark.circle.fill"]
        let missing = symbols.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        #expect(missing.isEmpty, "symbols that do not render: \(missing)")
    }
}
