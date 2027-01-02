import AppKit
import NoodleCore
import SwiftUI

/// One project: stack actions, then its service graph or its services' logs.
struct ComposeDetail: View {
    enum Tab: String, CaseIterable {
        case graph, logs
        var title: String { self == .graph ? String(localized: "Services") : String(localized: "Logs") }
    }

    let env: AppEnvironment
    let project: ComposeProjectInfo
    let checkout: GitCheckout?
    let showCount: Bool
    let close: () -> Void
    @State private var confirmDown = DemoFlags.has("--demo-compose-down")
    @State private var removeVolumes = false
    /// `--demo-compose=logs` or `columns` opens straight on the logs, for captures.
    @State private var tab: Tab = ["logs", "columns"].contains(DemoFlags.value("--demo-compose=")) ? .logs : .graph

    private var store: ComposeStore { env.compose }

    var body: some View {
        let busy = store.busy(project)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack {
                    DetailTitle(project.name, lines: 1)
                    if showCount {
                        Text("\(project.runningCount) of \(project.containers.count) running")
                            .font(.callout.monospacedDigit()).foregroundStyle(project.countColor).lineLimit(1)
                    }
                    Spacer()
                    Group {
                        Button("Open Folder", systemImage: "folder") { open(project.directory) }
                            .disabled(project.directory == nil).help("Open Folder")
                        Button("Open Compose File", systemImage: "doc.text") { open(project.configFiles.first) }
                            .disabled(project.configFiles.isEmpty).help("Open Compose File")
                    }
                    .labelStyle(.iconOnly).buttonStyle(.iconAction)
                    Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.borderless).hoverFill()
                        .foregroundStyle(.secondary)
                }
                if let checkout, let branch = checkout.branch {
                    Label(checkout.worktree.map { String(localized: "\(branch), worktree \($0)") } ?? branch, systemImage: "arrow.triangle.branch")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let progress = store.progress[project.name] {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(progress).font(.callout) }
                        .transition(.opacity)
                }
                actions(busy: busy)
                if !project.canRunFromFiles {
                    Text("Noodle can't find this project's compose file, so Up and Pull are off.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                FilterChips(items: Tab.allCases, selection: $tab, title: \.title).fixedSize()
            }
            .padding(.horizontal, Space.page).padding(.vertical, Space.m)
            Divider()
            ZStack {
                switch tab {
                case .graph: ComposeGraphView(env: env, project: project).transition(.opacity)
                case .logs:
                    LogsTab(env: env, project: project, sideBySide: DemoFlags.value("--demo-compose=") == "columns")
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .motion(Motion.standard, value: tab)
        .motion(Motion.snappy, value: store.progress[project.name])
        .sheet(isPresented: $confirmDown) { downSheet }
    }

    /// Start and Stop keep the containers; Up and Down go through `docker compose` and the project's files.
    private func actions(busy: Bool) -> some View {
        let pending = project.containers.contains { env.containers.pending[$0.id] != nil }
        // Two groups: what runs now on the left, what goes through the project's files on the right.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) { stateActions; Spacer(minLength: Space.xl); fileActions }
            VStack(alignment: .leading, spacing: Space.s) {
                WrapRow(spacing: Space.s, lineSpacing: Space.s) { stateActions }
                WrapRow(spacing: Space.s, lineSpacing: Space.s) { fileActions }
            }
        }
        .buttonStyle(.neutralAction).controlSize(.regular).disabled(busy || pending)
    }

    /// Start only while something is stopped, Stop only while something runs.
    @ViewBuilder private var stateActions: some View {
        if project.runningCount < project.containers.count {
            Button("Start", systemImage: "play.fill") { perform(.start) }.buttonStyle(ControlButtonStyle(tint: Status.running))
        }
        if project.runningCount > 0 {
            Button("Stop", systemImage: "stop.fill") { perform(.stop) }.buttonStyle(ControlButtonStyle(tint: Status.stopped))
        }
        Button("Restart", systemImage: "arrow.trianglehead.2.clockwise") { perform(.restart) }
    }

    @ViewBuilder private var fileActions: some View {
        Button("Up", systemImage: "arrow.up.circle") { run(.up) }.disabled(!project.canRunFromFiles)
        Button("Pull", systemImage: "arrow.down.circle") { run(.pull) }.disabled(!project.canRunFromFiles)
        Button("Down", systemImage: "trash") { removeVolumes = false; confirmDown = true }
    }

    private func perform(_ action: ContainersModel.Action) {
        Task { await env.containers.perform(action, project: project.name) }
    }

    private var downSheet: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Take down “\(project.name)”?").font(.headline)
            Text("Its containers and network are removed. Images and your project files are kept.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Remove volumes (deletes the project's data)", isOn: $removeVolumes)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { confirmDown = false }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                Button("Down") { confirmDown = false; run(.down(removeVolumes: removeVolumes)) }
                    .buttonStyle(ControlButtonStyle(tint: Status.stopped)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.panel).frame(width: 380)
    }

    private func run(_ action: ComposeAction) { Task { await store.run(action, on: project) } }

    private func open(_ path: String?) {
        guard let path else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}
