import SwiftUI

/// After a run: the files the agent changed in the copy, with Apply (copy back to the folder) and Discard (fresh copy).
struct ChatAgentReview: View {
    let store: ModelsPageStore
    @State private var shown: String?
    @State private var working = false

    private var agent: ChatAgentSession { store.agent }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let report = agent.report { reportLines(report) }
            if !agent.changes.isEmpty {
                Text(agent.changes.count == 1 ? String(localized: "1 file changed in the copy")
                     : String(localized: "\(agent.changes.count) files changed in the copy"))
                    .font(.callout.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        ForEach(agent.changes) { change in row(change) }
                    }
                }
                .frame(maxHeight: ChatAgentMetrics.detailHeight * 2)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Control.gap) {
                    Button("Apply to \(agent.folder?.lastPathComponent ?? "Folder")") { act { await agent.apply() } }
                        .buttonStyle(.primaryAction)
                        .disabled(agent.changes.allSatisfy { agent.excluded.contains($0.path) })
                        .help("Copies these changes into your folder. Nothing is committed; only the files listed here change.")
                    Button("Discard") { act { await agent.discard() } }.buttonStyle(.neutralAction)
                        .help("Throws the changes away and starts over from a fresh copy of your folder")
                    if working { ProgressView().controlSize(.small) }
                }
                .disabled(working)
            }
        }
        .cardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent changes")
    }

    private func row(_ change: ChatAgentChange) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(spacing: Space.s) {
                Toggle("Include \(change.path) in Apply", isOn: Binding(get: { !agent.excluded.contains(change.path) },
                                                                    set: { _ in agent.toggleExcluded(change.path) }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .help("Uncheck to leave this file out of Apply")
                rowButton(change)
            }
            if change.runsCode {
                Label("Can run code on this Mac later (a hook, task, workflow or executable). Read it before applying.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Status.warning).fixedSize(horizontal: false, vertical: true)
            }
            if shown == change.path, let workspace = agent.workspace {
                Text(workspace.diff(change)).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.s)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
                    .transition(.opacity)
            }
        }
    }

    private func rowButton(_ change: ChatAgentChange) -> some View {
        Button {
            Motion.animate(Motion.snappy) { shown = shown == change.path ? nil : change.path }
        } label: {
            HStack(spacing: Space.s) {
                Image(systemName: symbol(change.kind)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(change.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(kind(change.kind)).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight: RowSize.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind(change.kind)): \(change.path)")
    }

    @ViewBuilder private func reportLines(_ report: ChatAgentApplyReport) -> some View {
        if !report.applied.isEmpty {
            Label(report.applied.count == 1 ? String(localized: "Applied 1 file. Nothing was committed.")
                  : String(localized: "Applied \(report.applied.count) files. Nothing was committed."),
                  systemImage: "checkmark.circle").font(.caption)
        }
        ForEach(report.skipped, id: \.path) { item in
            Label("\(item.path): \(item.reason)", systemImage: "exclamationmark.triangle").font(.caption)
                .foregroundStyle(Status.warning).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func act(_ work: @escaping @MainActor () async -> Void) {
        working = true
        Task { await work(); working = false }
    }

    private func symbol(_ kind: ChatAgentChange.Kind) -> String {
        switch kind {
        case .added: "plus.square"
        case .modified: "pencil"
        case .deleted: "minus.square"
        }
    }

    private func kind(_ kind: ChatAgentChange.Kind) -> String {
        switch kind {
        case .added: String(localized: "Added")
        case .modified: String(localized: "Changed")
        case .deleted: String(localized: "Deleted")
        }
    }
}
