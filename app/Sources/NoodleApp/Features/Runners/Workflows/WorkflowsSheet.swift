import NoodleRunners
import SwiftUI

/// A repo's workflow files in its folder on this Mac: suggested edits with Apply, a mistake check, and a local run with
/// mocks whose steps read real, mocked or skipped. Opened from the repo's row on Runners > Repos.
struct WorkflowsSheet: View {
    let env: AppEnvironment
    @State private var model: WorkflowsModel
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss

    init(env: AppEnvironment, repo: String) {
        self.env = env
        _model = State(initialValue: WorkflowsModel(repo: repo))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                Text("Workflows for \(model.repo)").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { model.stop(); dismiss() }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
            }
            if let note = model.note { ErrorBanner(message: note) { model.note = nil } }
            folderRow
            if model.folder != nil {
                actions
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.m) {
                        if !model.log.isEmpty { WorkflowRunLog(lines: model.log) }
                        ForEach(model.suggestions) { item in
                            WorkflowSuggestionRow(item: item, disabled: model.busy || env.demo) { Task { await model.apply(item) } }
                            Divider()
                        }
                        if model.suggestions.isEmpty {
                            Text("No suggestions for these workflows.").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Choose this repo's folder on your Mac to see suggestions, check the workflows for mistakes and run them here with mocks.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(Space.page)
        .frame(minWidth: Control.listPopover.width + Space.xl * 6, minHeight: Control.listPopover.height + Space.xl * 8)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await model.choose(url) } }
        }
        .task { await model.reload() }
        .motion(Motion.standard, value: model.suggestions)
        .motion(Motion.standard, value: model.running)
    }

    private var folderRow: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(model.folder?.path ?? String(localized: "No folder chosen")).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(model.folder == nil ? .secondary : .primary)
            Spacer()
            Button(model.folder == nil ? "Choose Folder…" : "Change…") { choosing = true }.disabled(env.demo)
        }
    }

    private var actions: some View {
        HStack(spacing: Control.gap) {
            Picker("Workflow", selection: $model.workflow) {
                ForEach(model.workflows, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().fixedSize()
            TextField(String(localized: "Job (all)"), text: $model.job).textFieldStyle(.roundedBorder).frame(maxWidth: Tile.size * 4)
            if model.running {
                Button("Stop", systemImage: "stop.fill") { model.stop() }.tint(Status.stopped)
            } else {
                Button("Run Locally", systemImage: "play.fill") { model.run() }.tint(Status.running)
                    .disabled(model.workflow.isEmpty || model.busy || env.demo)
            }
            Button("Edit Mocks") { Task { await model.editMocks() } }.disabled(model.workflow.isEmpty || model.busy || env.demo)
            Spacer()
            Button("Check") { Task { await model.check() } }.disabled(model.busy || model.running || env.demo)
        }
    }
}
