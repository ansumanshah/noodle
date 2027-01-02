import NoodleCore
import SwiftUI

/// Compose projects in their own section: the list, and the selected project's detail beside it.
struct ComposePage: View {
    let env: AppEnvironment

    /// Read off the main thread when the folders change, keyed by project folder.
    @State private var checkouts: [String: GitCheckout] = [:]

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
                    DaemonDownView(env: env, message: message).transition(.opacity)
                } else if !env.containers.loaded {
                    LoadingState(label: String(localized: "Loading…")).transition(.opacity)
                } else if all.isEmpty {
                    EmptyState(symbol: "square.stack.3d.down.right", title: String(localized: "No Compose projects"),
                               message: String(localized: "Run docker compose up in a project folder. It appears here as soon as it starts."),
                               command: "docker compose up -d")
                } else if shown.isEmpty {
                    EmptyState.search(query)
                } else {
                    HStack(spacing: 0) {
                        if selected == nil || all.count > 1 {
                            list(shown, selection: $nav.selectedProject)
                                .frame(minWidth: ListPane.minWidth, maxWidth: selected == nil ? .infinity : ListPane.width,
                                       maxHeight: .infinity)
                            if selected != nil { Divider() }
                        }
                        if let selected {
                            ComposeDetail(env: env, project: selected, checkout: checkout(selected), showCount: all.count == 1) { nav.selectedProject = nil }
                                .id(selected.id)
                                .frame(minWidth: ListPane.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                                .background(WorkspaceStyle.content)
                                .transition(.slide(from: .trailing))
                        }
                    }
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

    private func list(_ shown: [ComposeProjectInfo], selection: Binding<String?>) -> some View {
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
                    rows(grouped[key] ?? [], selection: selection)
                }
            }
            .padding(.horizontal, Space.rowMargin).padding(.vertical, Space.s)
            .selectionKeys(grouped.keys.sorted().flatMap { (grouped[$0] ?? []).map(\.id) }, selection: selection)
        }
        .compactScrollbars()
        .motion(Motion.snappy, value: shown)
    }

    private func rows(_ projects: [ComposeProjectInfo], selection: Binding<String?>) -> some View {
        ForEach(projects) { project in
            ComposeRow(project: project, branch: checkout(project)?.branch, progress: env.compose.progress[project.name],
                       compact: selection.wrappedValue != nil)
                .selectableRow(selected: selection.wrappedValue == project.id) { selection.wrappedValue = project.id }
        }
    }
}

private struct ComposeRow: View {
    let project: ComposeProjectInfo
    let branch: String?
    let progress: String?
    /// Beside an open project the list is narrow: name and count only.
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                if compact {
                    Text(project.name).lineLimit(1)
                } else {
                    RowText(title: project.name, detail: [folder, branch].compactMap(\.self).joined(separator: " · "), cut: .middle)
                }
                Spacer(minLength: Space.s)
                if let progress {
                    ProgressView().controlSize(.small)
                    if !compact { Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                }
                Text(compact ? "\(project.runningCount)/\(project.containers.count)" : "\(project.runningCount) of \(project.containers.count) running")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(project.countColor)
                    .fixedSize()
            }
            if !compact {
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
        }
        .frame(minHeight: RowSize.height - 2 * Space.xxs)
        .padding(.vertical, compact ? 0 : Space.xxs)
    }

    private var folder: String {
        project.directory.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? String(localized: "Folder unknown")
    }
}
