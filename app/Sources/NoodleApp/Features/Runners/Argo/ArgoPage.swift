import NoodleCore
import NoodleRunners
import SwiftUI

/// What a team's own Argo CD deploys: what is live, behind Git or unwell. There is no Sync here, because this is usually production.
struct ArgoPage: View {
    let store: ArgoStore
    var search = ""
    var windowVisible = true
    @State private var selectedID: ArgoApp.ID?
    @State private var connecting = false
    @State private var disconnecting = false
    @State private var note: String?

    private struct Watched: Equatable { let server: ArgoServer?, isVisible: Bool }

    /// The ones that need someone come first.
    private var rows: [ArgoApp] {
        (store.apps ?? []).filter { ListFilter.matches(search, $0.name) || ListFilter.matches(search, $0.source) }
            .sorted { ($0.isWell ? 1 : 0, $0.name) < ($1.isWell ? 1 : 0, $1.name) }
    }
    private var selected: ArgoApp? { rows.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            if let note { ErrorBanner(message: note) { self.note = nil } }
            if store.server == nil {
                EmptyState(symbol: Route.argo.symbol, title: String(localized: "See what your team has deployed"),
                           message: String(localized: "Connect your team's Argo CD to see what is live, what is behind Git and what is unwell. Noodle only reads: it deploys and changes nothing."),
                           action: (String(localized: "Connect Argo CD…"), store.demo, { connecting = true }))
            } else {
                if let problem = store.problem { ServiceTrouble(problem: problem) { connecting = true }.transition(.opacity) }
                if let apps = store.apps {
                    if apps.isEmpty {
                        EmptyState(symbol: Route.argo.symbol, title: String(localized: "No applications"), message: String(localized: "This token sees no applications in Argo CD."))
                    } else if rows.isEmpty { EmptyState.search(search) } else { list }
                } else if store.problem == nil { LoadingState(label: String(localized: "Loading…")) } else { Spacer(minLength: 0) }
            }
        }
        .pageSummary(summary)
        .pageActions(store.server == nil ? [] : [PageAction(id: "disconnect-argo", title: "Disconnect Argo CD", symbol: "eject", disabled: store.demo) { disconnecting = true }])
        .sheet(isPresented: $connecting) {
            ServiceConnectSheet(title: "Connect Argo CD", example: "https://argocd.example.com",
                                hint: "Use a token limited to reading applications. Noodle saves it in Keychain to check their status in Argo CD.",
                                address: store.server?.url.absoluteString ?? "") { address, _, token in try await store.connect(address, token: token) }
        }
        .alert("Disconnect Argo CD?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive) { do { try store.disconnect() } catch { note = error.localizedDescription } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Noodle forgets the address and the token. Nothing changes in Argo CD.") }
        .task(id: Watched(server: store.server, isVisible: windowVisible)) { if !store.demo, windowVisible { await poll(every: .seconds(15)) { await store.refresh() } } }
        .onChange(of: rows.first?.id, initial: true) { if selected == nil { selectedID = $1 } }
        .motion(Motion.standard, value: selectedID)
        .motion(Motion.standard, value: store.apps)
        .motion(Motion.standard, value: store.problem)
    }

    private var summary: String? {
        guard let server = store.server else { return nil }
        let unwell = store.apps?.count { !$0.isWell } ?? 0
        return [server.url.host(), store.apps.map { Fmt.count($0.count, "application") }, unwell > 0 ? String(localized: "\(unwell) to look at") : nil]
            .compactMap(\.self).joined(separator: " · ")
    }

    private var list: some View {
        HSplitView {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { app in ArgoRow(app: app).frame(minHeight: RowSize.height - 2 * Space.xxs).selectableRow(selected: selectedID == app.id) { selectedID = app.id } }
                }
                .padding(Space.s)
                .selectionKeys(rows.map(\.id), selection: $selectedID)
            }
            .frame(minWidth: BuildsPage.listMinWidth, idealWidth: BuildsPage.listMinWidth + 60)
            detail.frame(minWidth: BuildsPage.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var detail: some View {
        if let app = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.panel) {
                    HStack(spacing: Space.s) {
                        Text(app.name).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let url = store.server?.page(app) { Link("Open in Argo CD", destination: url).font(.callout) }
                    }
                    if !app.problem.isEmpty {
                        Label(app.problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.warningInk).textSelection(.enabled)
                    }
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.panel, verticalSpacing: Space.s) {
                        fact("Git", app.syncWord)
                        fact("Health", app.health)
                        fact("Source", app.source)
                        fact("Revision", app.revision)
                        fact("Namespace", app.namespace)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.page)
            }
        } else {
            EmptyState(symbol: Route.argo.symbol, title: String(localized: "Select an application"), message: "", compact: true)
        }
    }

    @ViewBuilder private func fact(_ name: LocalizedStringKey, _ value: String) -> some View {
        if !value.isEmpty { GridRow { Text(name).foregroundStyle(.secondary); Text(value).textSelection(.enabled) } }
    }
}

extension ArgoApp {
    /// Live as Git says, and healthy.
    var isWell: Bool { sync == "Synced" && health == "Healthy" && problem.isEmpty }
    var syncWord: String {
        switch sync {
        case "Synced": String(localized: "In sync")
        case "OutOfSync": String(localized: "Behind Git")
        default: sync
        }
    }
}
