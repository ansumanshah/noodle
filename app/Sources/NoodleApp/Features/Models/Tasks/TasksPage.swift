import NoodleAgent
import NoodleModels
import SwiftUI

/// Tasks: Claude Code or Codex works on a copy of a folder in a container. The list on the left, the selected task on the right.
struct TasksPage: View {
    @Bindable var store: TasksStore
    let windowVisible: Bool
    @State private var selected: String?
    @State private var draft: TaskDraft?
    @State private var removing: AgentRunMeta?

    init(store: TasksStore, selected: String? = nil, windowVisible: Bool = true) {
        self.store = store
        self.windowVisible = windowVisible
        _selected = State(initialValue: selected)
    }

    private var shown: AgentRunMeta? { store.tasks.first { $0.id == (selected ?? store.current) } ?? store.tasks.first }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = store.problem { ErrorBanner(message: problem) { store.problem = nil } }
            if store.work == .running, store.current == nil { TaskStarting(store: store).transition(.opacity) }
            if store.work == .settingUp {
                TaskSetupProgress(store: store).transition(.opacity)
            } else if store.hasSandbox == false, store.tasks.isEmpty {
                EmptyState(symbol: Route.tasks.symbol, title: String(localized: "Set up Tasks"),
                           message: String(localized: "Give Claude Code a task and it works on a copy of your folder, in a container. You see every change before it reaches your files. Setting up downloads Claude Code, about 400 MB, once."),
                           action: (String(localized: "Set Up"), store.demo, { store.setUp() }),
                           secondary: (String(localized: "Use Codex Instead"), { store.setUp(.codex) }))
                    .transition(.opacity)
            } else if let shown {
                HStack(alignment: .top, spacing: 0) {
                    list(shown).frame(width: ToolServerMetrics.listWidth)
                    Divider()
                    TaskDetail(store: store, task: shown, again: { draft = TaskDraft(again: shown) }, remove: { removing = shown }).id(shown.id).transition(.opacity)
                }
                .transition(.opacity)
            } else {
                EmptyState(symbol: Route.tasks.symbol, title: String(localized: "No tasks yet"),
                           message: String(localized: "Claude Code or Codex works on a copy of your folder in a container, with Claude, OpenAI or a model on this Mac. Your files change only when you press Apply."),
                           action: (String(localized: "New Task…"), store.demo || store.work != nil, { draft = store.nextDraft }))
                    .transition(.opacity)
            }
        }
        .motion(Motion.standard, value: shown?.id)
        // Set up from New Task: it opens again with what was written there.
        .onChange(of: store.work) { before, now in
            if before == .settingUp, now == nil, windowVisible, let kept = store.draftAfterSetup { draft = kept }
        }
        .onChange(of: selected) { if selected != nil { store.problem = nil } }   // what it says was about the other task
        .motion(Motion.standard, value: store.work)
        .motion(Motion.standard, value: store.current)
        .motion(Motion.standard, value: store.hasSandbox)
        .pageActions([action])
        .sheet(item: $draft) { TaskSheet(store: store, started: { selected = nil }, draft: $0) }
        .alert("Remove this task?", isPresented: $removing.isPresent(), presenting: removing) { task in
            Button("Remove", role: .destructive) { Task { selected = nil; await store.remove(task.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This deletes its record and its changes. Anything you applied stays in your folder and can't be undone here any more.")
        }
        .task(id: [windowVisible, store.needsWatching]) {
            guard windowVisible else { return }
            await store.refresh()
            if store.localModels == nil, store.tasks.contains(where: { $0.local == true }) { await store.loadModels() }   // for their names
            // A task on this Mac loads its model itself, so the footer has to look.
            if !store.demo { await ModelsPage.existingStore(demo: false)?.pollStatus() }
            // The spending so far, and the end of a task this app has no output from. Nothing runs while no task does.
            while store.needsWatching {
                do { try await Task.sleep(for: .seconds(3), tolerance: .seconds(1)) } catch { return }
                await store.refresh()
            }
        }
    }

    /// Set Up again after an update brought a new Claude Code version, with the earlier tasks still listed.
    private var action: PageAction {
        let busy = store.demo || store.work != nil || store.isBusyElsewhere
        return store.hasSandbox == false
            ? PageAction(id: "set-up-tasks", title: "Set Up", symbol: "arrow.down.circle", iconOnly: false, disabled: busy) { store.setUp() }
            : PageAction(id: "new-task", title: "New Task", symbol: "plus", disabled: busy) { draft = store.nextDraft }
    }

    private func list(_ shown: AgentRunMeta) -> some View {
        ScrollView {
            VStack(spacing: Space.xxs) {
                ForEach(store.tasks, id: \.id) { task in
                    HStack(spacing: Space.s) {
                        ModelStatusDot(color: store.color(task))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(task.task).font(.callout.weight(.medium)).lineLimit(1)
                            Text("\((task.folder as NSString).lastPathComponent) · \(store.status(task))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .selectableRow(selected: task.id == shown.id) { selected = task.id }
                }
            }
            .padding(Space.s)
        }
        .selectionKeys(store.tasks.map(\.id), selection: $selected)
    }
}

/// Between Start and the task's own record: the engine may have to start first.
private struct TaskStarting: View {
    let store: TasksStore
    var body: some View {
        HStack(spacing: Space.s) {
            ProgressView().controlSize(.small)
            Text("Starting the task…").font(.callout)
            Spacer(minLength: 0)
            Button("Stop") { store.stop() }.buttonStyle(.neutralAction).foregroundStyle(Status.errorInk)
        }
        .padding(.horizontal, Space.page).padding(.vertical, Space.s)
    }
}

/// Setting up: what the build says, and Stop.
private struct TaskSetupProgress: View {
    let store: TasksStore
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                ProgressView().controlSize(.small)
                Text("Setting up \(store.settingUp.name)…").font(.headline)
                Spacer(minLength: 0)
                Button("Stop") { store.stop() }.buttonStyle(.neutralAction).foregroundStyle(Status.errorInk)
            }
            TaskLog(lines: store.log)
        }
        .padding(Space.page)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

extension TasksStore {
    func modelName(_ id: String) -> String { localModels?.first { $0.id == id }?.name ?? LocalModel.displayName(forID: id) }

    func status(_ task: AgentRunMeta) -> String {
        switch task.status {
        case .running: isRunning(task) ? String(localized: "Running") : String(localized: "Interrupted")
        case .succeeded: task.filesChanged.isEmpty ? String(localized: "Done, no changes") : String(localized: "Ready to review")
        case .failed: String(localized: "Failed")
        case .budgetExceeded: String(localized: "Spending limit reached")
        case .timedOut: String(localized: "Time limit reached")
        case .cancelled: String(localized: "Stopped")
        case .applied: String(localized: "Applied")
        }
    }

    func color(_ task: AgentRunMeta) -> Color {
        switch task.status {
        case .running: isRunning(task) ? Status.running : .secondary
        case .failed: Status.error
        case .budgetExceeded, .timedOut: Status.warning
        case .succeeded, .cancelled, .applied: .secondary
        }
    }
}
