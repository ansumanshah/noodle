import NoodleCore
import SwiftUI

/// Compose projects in their own section: the list, or the open project.
struct ComposePage: View {
    let env: AppEnvironment

    /// Read off the main thread when the folders change, keyed by project folder.
    @State private var checkouts: [String: GitCheckout] = [:]

    /// Up and Down move through the list; Return opens. Selecting would open a project at the first key.
    @FocusState private var focused: String?

    private var projects: [ComposeProjectInfo] { ComposeProjects.group(env.containers.items) }

    var body: some View {
        @Bindable var nav = env.nav
        let query = env.nav.search.trimmingCharacters(in: .whitespaces)
        let all = projects
        let shown = all.filter { ListFilter.matches(query, $0.name, $0.directory, checkout($0)?.branch) }
        let selected = all.first { $0.id == nav.selectedProject }
        VStack(spacing: 0) {
            ZStack {
                if case .down(let message) = env.connection.phase, !env.containers.loaded {
                    DaemonDownView(env: env, message: message).transition(.swap)
                } else if !env.containers.loaded {
                    LoadingState(label: String(localized: "Loading…")).transition(.swap)
                } else if all.isEmpty {
                    EmptyState(symbol: "square.stack.3d.down.right", title: String(localized: "No Compose projects"),
                               message: String(localized: "Run docker compose up in a project folder. It appears here as soon as it starts."),
                               command: "docker compose up -d")
                } else if let selected, query.isEmpty {
                    // The sidebar lists the projects, so an open one takes the whole page. A search brings the list back.
                    ComposeDetail(env: env, project: selected, checkout: checkout(selected)) { nav.selectedProject = nil }
                        .id(selected.id)
                        .transition(.swap)
                } else if shown.isEmpty {
                    EmptyState.search(query)
                } else {
                    list(shown).transition(.swap)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if let e = env.compose.error { ErrorBanner(message: e) { env.compose.error = nil } }
            }
        }
        .pageSummary(String(localized: "\(Fmt.count(all.count, "project")), \(all.filter { $0.runningCount > 0 }.count) running"))
        .motion(Motion.standard, value: nav.selectedProject)
        .motion(Motion.standard, value: env.containers.loaded)
        .motion(Motion.snappy, value: env.compose.error)
        .task { try? await env.containers.refresh() }
        .task(id: Set(all.compactMap(\.directory))) {
            let folders = Set(all.compactMap(\.directory))
            let found = await Task.detached {
                folders.reduce(into: [String: GitCheckout]()) { $0[$1] = GitCheckout(directory: $1) }
            }.value
            Motion.animate { checkouts = found }
        }
    }

    private func checkout(_ project: ComposeProjectInfo) -> GitCheckout? { project.directory.flatMap { checkouts[$0] } }

    private func list(_ shown: [ComposeProjectInfo]) -> some View {
        // A repository with worktree stacks gets its own heading; everything else stays one flat list.
        let trees = Set(shown.compactMap { checkout($0)?.worktree == nil ? nil : checkout($0)?.commonDirectory })
        let grouped = Dictionary(grouping: shown) { checkout($0).flatMap { trees.contains($0.commonDirectory) ? $0.commonDirectory : nil } ?? "" }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.xxs) {
                ForEach(grouped.keys.sorted(), id: \.self) { key in
                    if let name = grouped[key]?.first.flatMap({ checkout($0)?.repository }), !key.isEmpty {
                        Text(name).font(.callout.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, Space.s).padding(.top, Space.s)
                    }
                    rows(grouped[key] ?? [])
                }
            }
            .padding(.horizontal, Space.rowMargin).padding(.vertical, Space.s)
            .selectionKeys(grouped.keys.sorted().flatMap { (grouped[$0] ?? []).map(\.id) }, selection: Binding(get: { focused }, set: { focused = $0 }))
        }
        .compactScrollbars()
        .motion(Motion.snappy, value: shown)
    }

    private func rows(_ projects: [ComposeProjectInfo]) -> some View {
        ForEach(projects) { project in
            ComposeRow(project: project, branch: checkout(project)?.branch, progress: env.compose.progress[project.name])
                .selectableRow(selected: (focused ?? env.nav.selectedProject) == project.id) {
                    env.nav.search = ""
                    env.nav.selectedProject = project.id
                }
                .focused($focused, equals: project.id)
        }
    }
}

private struct ComposeRow: View {
    let project: ComposeProjectInfo
    let branch: String?
    let progress: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                RowText(title: project.name, detail: [folder, branch].compactMap(\.self).joined(separator: " · "), cut: .middle)
                Spacer(minLength: Space.s)
                if let progress {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("\(project.runningCount) of \(project.containers.count) running")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(project.countColor)
                    .fixedSize()
            }
            WrapRow(spacing: Space.m) {
                ForEach(project.containers.sorted { ($0.service ?? $0.name) < ($1.service ?? $1.name) }) { container in
                    HStack(spacing: Space.xs) {
                        StatusDot(color: ContainerLight.color(container))
                        Text(container.service ?? container.name).font(.callout).lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(container.service ?? container.name), \(Fmt.state(container.state))")
                }
            }
        }
        .padding(.vertical, Space.xxs)
    }

    private var folder: String {
        project.directory.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? String(localized: "Folder unknown")
    }
}
