import SwiftUI
import NoodleRunners

struct DetailRouter: View {
    let env: AppEnvironment
    var sidebarHidden = false
    private var dataStore: DataStore {
        let store = DataConnections.shared(demo: env.demo).current
        store.showContainer = { env.nav.open(.container($0)) }
        store.showsAnswer = { env.nav.open(.route(.data)) }
        return store
    }

    var body: some View {
        // A stack, so the whole page is one view to swap.
        ZStack {
            switch env.nav.route {
            case .overview: OverviewPage(env: env)
            case .containers: ContainersPage(env: env)
            case .compose: ComposePage(env: env)
            case .images: ImagesPage(env: env)
            case .volumes: VolumesPage(env: env)
            case .networks: NetworksPage(env: env)
            case .machines: MachinesPage(env: env, showsUsageInHeader: sidebarHidden)
            case .kubernetes: KubernetesPage(store: env.kubernetes, search: env.nav.search)
            case .builds: BuildsPage(env: env)
            case .runners: RunnersPage(env: env)
            case .runnerRepos: RunnerReposPage(env: env)
            case .runnerJobs: RunnerJobsPage(env: env)
            case .runnerCaches: RunnerCachesPage(env: env)
            case .githubRuns: GitHubRunsPage(store: .shared(demo: env.demo), search: env.nav.search, windowVisible: env.demo || env.sync.windowVisible)
            case .argo: ArgoPage(store: .shared(demo: env.demo), search: env.nav.search, windowVisible: env.demo || env.sync.windowVisible)
            case .jenkins: JenkinsPage(store: .shared(demo: env.demo), search: env.nav.search, windowVisible: env.demo || env.sync.windowVisible)
            case .tools: ToolServersPage(store: .shared(demo: env.demo))
            case .data: DataPage(store: dataStore).id(dataStore.id)
            case .tables: DataWorkspacePage(store: dataStore).id(dataStore.id)
            case .tasks: TasksPage(store: .shared(demo: env.demo), windowVisible: env.demo || env.sync.windowVisible)
            case .chat, .create, .library, .connections:
                ModelsPage(demo: env.demo, section: env.nav.route, windowVisible: env.sync.windowVisible,
                           open: { env.nav.open(.route($0)) })
            }
        }
        // Before the id: a transition set outside it is ignored, and both pages fade over each other.
        .transition(.swap)
        .id(env.nav.route)
        .environment(\.productTone, env.nav.route.tone)
        // Links, progress and switches take the mode's ink; buttons keep their own styles.
        .tint(env.nav.route.tone.ink)
        .buttonStyle(.neutralAction)   // every page button is one control; explicit styles below win
        .environment(\.docsURL, env.nav.route.docsURL)
        .motion(Motion.standard, value: env.nav.route)
    }
}
