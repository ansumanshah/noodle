import AppKit
import NoodleAgent
import SwiftUI

/// New task: the folder, what to do, which model, and its limits.
struct TaskSheet: View {
    let store: TasksStore
    let started: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State var draft = TaskDraft()
    @State private var key = ""
    @State private var problem: String?

    /// The model needs an agent that was never downloaded, or only in an older version.
    private var isMissing: Bool { store.sandboxes.map { !$0.contains(draft.agent) } ?? false }
    private var hasKey: Bool { store.keys.contains(draft.agent) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("New Task").font(.title3.weight(.semibold))
            HStack(spacing: Space.s) {
                Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(draft.folder.isEmpty ? String(localized: "No folder chosen") : (draft.folder as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(draft.folder.isEmpty ? .secondary : .primary)
                Spacer(minLength: 0)
                Button("Choose Folder…", action: choose).buttonStyle(.neutralAction)
            }
            TextEditor(text: $draft.task).font(.callout).scrollContentBackground(.hidden).padding(Space.s)
                .frame(height: ToolServerMetrics.pasteHeight)
                .overlay(alignment: .topLeading) {
                    if draft.task.isEmpty {
                        // The editor's own text starts one line-fragment padding further in.
                        Text("What should \(draft.agent.name) do? For example: fix the failing test in cart.js").font(.callout)
                            .foregroundStyle(.tertiary).padding(.vertical, Space.s).padding(.horizontal, Space.s + Space.xs)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
                .accessibilityLabel("What should \(draft.agent.name) do?")
            Picker("Model", selection: $draft.model) {
                Section("Claude") { ForEach(AgentSandbox.claudeModels, id: \.self) { Text(TaskDraft.name($0)).tag($0) } }
                Section("OpenAI") { ForEach(AgentSandbox.codexModels, id: \.self) { Text(TaskDraft.name($0)).tag($0) } }
                if let models = store.localModels, !models.isEmpty {
                    Section("On This Mac") { ForEach(models) { Text($0.name).tag($0.id) } }
                }
            }.fixedSize()
            HStack(spacing: Space.m) {
                if !draft.isLocal {
                    Picker("Spend up to", selection: $draft.budget) { ForEach(TaskDraft.budgets, id: \.self) { Text($0.formatted(.currency(code: "USD"))).tag($0) } }.fixedSize()
                }
                Picker("Stop after", selection: $draft.minutes) { ForEach(TaskDraft.limits, id: \.self) { Text("\($0) min").tag($0) } }.fixedSize()
            }
            if draft.isLocal {
                Label("Free. Works best for a small, clear task, such as one bug or one function.", systemImage: "desktopcomputer").font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isMissing {
                Label("\(draft.agent.name) is not set up yet. It is downloaded once, about 400 MB, and what you wrote stays here.", systemImage: "arrow.down.circle").font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !draft.isLocal {
                keyRow
            }
            Text(draft.isLocal
                ? "The folder is copied, secrets in it included. The model runs on this Mac and nothing goes to Anthropic. The container reaches only that model, package registries and sites you allowed for this folder."
                : "The folder is copied, secrets in it included, and \(draft.agent.name) sends what it reads to \(draft.agent.company). Its container reaches only \(draft.agent.company), package registries and sites you allowed for this folder.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.callout).foregroundStyle(Status.errorInk).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                if isMissing {
                    Button("Set Up \(draft.agent.name)") { store.setUp(draft.agent, keeping: draft); dismiss() }
                        .buttonStyle(.primaryAction).keyboardShortcut(.defaultAction).disabled(store.demo)
                } else {
                    Button("Start", action: start).buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
                        .disabled(!draft.isReady || !draft.isLocal && !hasKey && key.isEmpty)
                }
            }
        }
        .padding(Space.page)
        .frame(width: ToolServerMetrics.sheetWidth)
        .motion(Motion.standard, value: hasKey)
        .motion(Motion.standard, value: draft.agent)
        .onChange(of: draft.agent) { key = "" }   // a key typed for one company never goes to the other
        .motion(Motion.standard, value: draft.isLocal)
        // A small model on this Mac takes longer over each step. A limit the person chose stays.
        .onChange(of: draft.isLocal) { _, local in if draft.minutes == (local ? 20 : 60) { draft.minutes = local ? 60 : 20 } }
        .task { await store.loadModels() }
    }

    @ViewBuilder private var keyRow: some View {
        if hasKey {
            HStack(spacing: Space.s) {
                Label("Uses the \(draft.agent.company) API key in your Keychain", systemImage: "key").font(.callout)
                Spacer(minLength: 0)
                Button("Forget Key") { store.forgetKey(for: draft.agent) }.buttonStyle(.neutralAction)
            }
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                SecureField("\(draft.agent.company) API key", text: $key).textFieldStyle(.roundedBorder)
                Text("Noodle saves this key in Keychain to pay for API calls. \(draft.agent.name) never sees the key.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choose() {
        if let url = NSOpenPanel.folder(prompt: String(localized: "Use Folder")) { draft.folder = url.path }
    }

    private func start() {
        do {
            var config = AgentRunConfig(folder: draft.folder, task: draft.task)
            (config.model, config.local) = (draft.model, draft.isLocal)
            _ = try config.validate()
            if !draft.isLocal, !hasKey { try store.saveKey(key, for: draft.agent) }
        } catch { problem = error.localizedDescription; return }
        store.start(draft)
        started()
        dismiss()
    }
}
