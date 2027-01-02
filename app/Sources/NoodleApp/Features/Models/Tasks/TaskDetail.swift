import NoodleAgent
import SwiftUI

/// One task: what was asked, what it did and cost, what it was refused, and its changes with Apply.
struct TaskDetail: View {
    let store: TasksStore
    let task: AgentRunMeta
    let again: () -> Void
    let remove: () -> Void
    @State private var changes: TaskChanges?
    @State private var confirming = false
    @State private var applying = false

    init(store: TasksStore, task: AgentRunMeta, again: @escaping () -> Void = {}, remove: @escaping () -> Void) {
        (self.store, self.task, self.again, self.remove) = (store, task, again, remove)
        _changes = State(initialValue: store.demo ? TaskChanges(patch: Data(TasksDemo.patch.utf8)) : nil)
    }

    private var isRunning: Bool { store.isRunning(task) }
    private var canUndo: Bool { task.status == .applied && task.statusBeforeApply != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.page) {
                header
                if isRunning { activity }
                if let summary = task.summary, !summary.isEmpty { section(task.status == .failed ? "What went wrong" : "What it did") { Text(TaskDraft.explained(AgentEvent.printable(summary))).textSelection(.enabled) } }
                if let note = task.note, !isRunning, task.status != .applied {
                    Text(AgentEvent.printable(note)).font(.callout).foregroundStyle(Status.errorInk).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !isRunning, task.filesChanged.isEmpty, task.status != .succeeded {
                    Text("Your folder is as it was.").font(.callout).foregroundStyle(.secondary)
                }
                refused
                if let changes { review(changes) }
            }
            .detailPadding()
        }
        .task(id: task.endedAt) { if !isRunning, !store.demo { changes = await store.changes(task.id) } }
        .motion(Motion.standard, loaded: changes)
        .alert("Apply changes that can run code?", isPresented: $confirming) {
            Button("Apply") { apply() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The files with a warning can start programs on this Mac later. Apply only if you read them.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            DetailTitle(task.task, lines: 6).fixedSize(horizontal: false, vertical: true)
            Text("\((task.folder as NSString).abbreviatingWithTildeInPath) · \(task.startedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.callout).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            // The status and the buttons take two rows when a narrow window cannot hold both on one.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s) { statusLine; Spacer(minLength: 0); actions }
                VStack(alignment: .leading, spacing: Space.s) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.s) { statusLine }
                        // What it cost goes below the status before it breaks in the middle.
                        VStack(alignment: .leading, spacing: Space.xxs) { statusLine }
                    }
                    HStack(spacing: Space.s) { actions }
                }
            }
            .font(.callout)
        }
    }

    @ViewBuilder private var statusLine: some View {
        Label(store.status(task), systemImage: "circle.fill").labelStyle(TaskStatusLabelStyle(color: store.color(task))).fixedSize()
        if isRunning { Text(task.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary).accessibilityLabel("Running for") }
        Text(cost).foregroundStyle(.secondary)
    }

    @ViewBuilder private var actions: some View {
        if task.id == store.current {
            Button("Stop") { store.stop() }.buttonStyle(.neutralAction).foregroundStyle(Status.errorInk)
        } else if !isRunning {
            if task.status != .applied { Button("Try Again…", action: again).buttonStyle(.neutralAction).disabled(store.demo || store.work != nil) }
            Button("Remove…", action: remove).buttonStyle(.neutralAction).disabled(store.demo)
        }
    }

    private var cost: String {
        guard task.local != true else { return String(localized: "Free · \(store.modelName(task.model))") }
        return String(localized: "\(dollars(task.gatewaySpentUSD)) of \(dollars(task.budgetUSD)) · \(TaskDraft.name(task.model))")
    }

    private func dollars(_ amount: Double) -> String { amount.formatted(.currency(code: "USD")) }

    @ViewBuilder private var activity: some View {
        if task.id == store.current {
            section("Activity") { TaskLog(lines: store.log) }
        } else {
            Text("This task was started in Terminal or before Noodle was reopened, so it can't be stopped here. It ends when it is done or reaches a limit, and its changes appear here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var refused: some View {
        let sites = store.refused(task)
        if !sites.isEmpty, !isRunning {
            section("Sites it could not reach") {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(sites, id: \.self) { site in
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Space.s) { Text(site).font(.callout.monospaced()).fixedSize(); Spacer(minLength: 0); allow(site) }
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text(site).font(.callout.monospaced()).unhyphenated().fixedSize(horizontal: false, vertical: true)
                                allow(site)
                            }
                        }
                    }
                    Text("The next task on this folder can then reach the site, also to send data to it.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func allow(_ site: String) -> some View {
        Button("Allow for This Folder") { store.allow(site, for: task) }.buttonStyle(.neutralAction).disabled(store.demo)
            .accessibilityLabel("Allow \(site) for this folder")
    }

    private func review(_ changes: TaskChanges) -> some View {
        section(task.filesChanged.count == 1 ? "1 file changed" : "\(task.filesChanged.count) files changed") {
            VStack(alignment: .leading, spacing: Space.s) {
                ForEach(Array(changes.findings.enumerated()), id: \.offset) { _, finding in
                    Label("\(ChatAgentPolicy.visible(finding.path)): \(finding.reason)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Status.warningInk).fixedSize(horizontal: false, vertical: true)
                }
                TaskLog(diff: changes.coloured)
                if changes.isCut {
                    Text("Only the first part is shown. See all of it with: noodle agent diff \(task.id)").font(.caption).foregroundStyle(Status.warningInk).textSelection(.enabled)
                }
                HStack(spacing: Space.s) {
                    if canUndo {
                        Button("Undo") { work { await store.undo(task.id) } }.buttonStyle(.neutralAction).disabled(store.demo || applying)
                    } else {
                        Button("Apply to \((task.folder as NSString).lastPathComponent)") { if changes.findings.isEmpty { apply() } else { confirming = true } }
                            .buttonStyle(.primaryAction).disabled(store.demo || applying || task.status == .applied)
                    }
                    if applying { ProgressView().controlSize(.small) }
                    Text(canUndo ? "Applied. Undo takes these changes out of your folder again." : task.status == .applied ? "Already applied." : "Copies the changes into your folder. Nothing is committed.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func apply() {
        guard let changes else { return }
        work { await store.apply(changes, of: task.id) }
    }

    private func work(_ action: @escaping @MainActor () async -> Void) {
        applying = true
        Task { await action(); applying = false }
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).font(.headline)
            content()
        }
        .cardSurface(tinted: false)
    }
}

private struct TaskStatusLabelStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.xs) { StatusDot(color: color); configuration.title }
    }
}
