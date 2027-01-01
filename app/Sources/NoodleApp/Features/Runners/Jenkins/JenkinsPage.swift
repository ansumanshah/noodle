import NoodleRunners
import SwiftUI

/// Recent builds of every job in a Jenkins, newest first. Selecting one shows the end of its log.
struct JenkinsPage: View {
    let store: JenkinsStore
    var search = ""
    var windowVisible = true
    @State private var selectedID: JenkinsBuild.ID?
    @State private var connecting: ConnectRequest?
    @State private var disconnecting = false
    @State private var note: String?

    /// What the sheet starts with.
    struct ConnectRequest: Identifiable { let id = UUID(); var address = "", user = "" }

    private struct Watched: Equatable { let server: JenkinsServer?, isVisible: Bool }
    /// Not the whole build: how long it has run changes with every read, and would start the log over.
    private struct Followed: Equatable { let id: JenkinsBuild.ID?, isRunning: Bool, isVisible: Bool }

    private var rows: [JenkinsBuild] { (store.builds ?? []).filter { ListFilter.matches(search, $0.name) } }
    private var selected: JenkinsBuild? { rows.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            if let note { ErrorBanner(message: note) { self.note = nil } }
            if store.server == nil { welcome } else {
                if let problem = store.problem {
                    ServiceTrouble(problem: problem) { connecting = .init(address: store.server?.url.absoluteString ?? "", user: store.server?.user ?? "") }.transition(.opacity)
                 }
                if let builds = store.builds {
                    if builds.isEmpty {
                        EmptyState(symbol: Route.jenkins.symbol, title: String(localized: "No builds yet"), message: String(localized: "Builds show up here once a job has run."))
                    } else if rows.isEmpty { EmptyState.search(search) } else { list }
                } else if store.problem == nil { LoadingState(label: String(localized: "Loading…")) } else { Spacer(minLength: 0) }
            }
        }
        .pageSummary(store.server.map { server in
            [server.url.host(), store.builds.map { Fmt.count($0.count, "build") }].compactMap(\.self).joined(separator: " · ")
        })
        .pageActions(store.server == nil ? [] : [PageAction(id: "disconnect-jenkins", title: "Disconnect Jenkins", symbol: "eject", disabled: store.demo) { disconnecting = true }])
        .sheet(item: $connecting) { start in
            ServiceConnectSheet(title: "Connect Jenkins", example: "https://jenkins.example.com", asksName: true,
                                hint: "Create a token in Jenkins under Security. Noodle saves your login in Keychain to check builds. For public access, leave both fields blank.",
                                address: start.address, user: start.user) { try await store.connect($0, user: $1, token: $2) }
        }
        .alert("Disconnect Jenkins?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive) { do { try store.disconnect() } catch { note = error.localizedDescription } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Noodle forgets the address and the token. Nothing changes in Jenkins.") }
        .task(id: Watched(server: store.server, isVisible: windowVisible)) { if !store.demo, windowVisible { await poll(every: .seconds(5)) { await store.refresh() } } }
        .task(id: Followed(id: selected?.id, isRunning: selected?.result == .running, isVisible: windowVisible)) { await followLog() }
        .onChange(of: rows.first?.id, initial: true) { if selected == nil { selectedID = $1 } }
        .motion(Motion.standard, value: selectedID)
        .motion(Motion.standard, value: store.builds)
        .motion(Motion.standard, value: store.problem)
        .motion(Motion.standard, value: store.nearby)
    }

    // MARK: Before connecting

    private var welcome: some View {
        let found = store.nearby.first
        return EmptyState(symbol: Route.jenkins.symbol, title: String(localized: "See your Jenkins builds here"),
                          message: found.map { String(localized: "\($0.name) is running in Noodle. Connect it to see its builds and their logs.") }
                              ?? String(localized: "Builds of every job in one list, each with its log. Noodle only reads: it starts and changes nothing."),
                          action: (found == nil ? String(localized: "Connect Jenkins…") : String(localized: "Connect"), store.demo, { found.map(open) ?? (connecting = .init()) }),
                          secondary: found == nil ? nil : (String(localized: "Use Another…"), { connecting = .init() }))
    }

    /// Some let anyone read. The others are asked for a name and a token.
    private func open(_ found: JenkinsStore.Nearby) {
        Task {
            do { try await store.connect(found.address) } catch let problem as ServiceProblem where problem.needsSignIn { connecting = .init(address: found.address) } catch is CancellationError {} catch { note = error.localizedDescription }
        }
    }

    // MARK: Builds

    private var list: some View {
        HSplitView {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { build in BuildRow(result: build.result, title: build.name, subtitle: "#\(build.number)", started: build.started, seconds: build.seconds).selectableRow(selected: selectedID == build.id) { selectedID = build.id } }
                }
                .padding(Space.s)
                .selectionKeys(rows.map(\.id), selection: $selectedID)
            }
            .frame(minWidth: BuildsPage.listMinWidth, idealWidth: BuildsPage.listMinWidth + 60)
            detail.frame(minWidth: BuildsPage.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var detail: some View {
        if let build = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.panel) {
                    HStack(spacing: Space.s) {
                        Text(build.name).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let url = store.server.flatMap({ JenkinsClient($0).page(build) }) { Link("Open in Jenkins", destination: url).font(.callout) }
                    }
                    Text(verbatim: "#\(build.number) · \(build.result.word) · \(RunnerRows.duration(build.seconds))").font(.callout).foregroundStyle(.secondary)
                    Text("Log").font(.headline)
                    Text(store.log?.id == build.id ? RunnerRows.logLines(store.log?.text) : String(localized: "Loading…"))
                        .font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .box(padding: Space.m)
                }
                .padding(Space.page)
            }
        } else {
            EmptyState(symbol: Route.jenkins.symbol, title: String(localized: "Select a build"), message: "", compact: true)
        }
    }

    /// A running build's log grows; a finished one is read once.
    private func followLog() async {
        guard let build = selected else { return }
        await store.loadLog(build)
        guard build.result == .running, windowVisible, !store.demo else { return }
        await poll(every: .seconds(3), runFirst: false) { await store.loadLog(build) }
    }
}
