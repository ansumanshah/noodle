import SwiftUI

/// After a run: the files the agent changed in the copy, with Apply (copy back to the folder) and Discard (fresh copy).
struct ChatAgentReview: View {
    let store: ModelsPageStore
    @State private var shown: String?
    @State private var working = false

    private var agent: ChatAgentSession { store.agent }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let report = agent.report { ChatAgentReport(agent: agent, report: report) }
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
                        .help("Copies these changes into your folder. You can undo it. Deleted files go to the Trash. Nothing is committed; only the files listed here change.")
                    Button("Discard") { act { await agent.discard() } }.buttonStyle(.neutralAction)
                        .help("Throws the changes away and starts over from a fresh copy of your folder")
                    if working { ProgressView().controlSize(.small) }
                }
                .disabled(working || agent.changingFolder)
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
                warning(String(localized: "Can run code on this Mac later (a hook, task, workflow or executable). Read it before applying."))
            }
            switch change.unseen {
            case .old(let bytes)?:
                warning(String(localized: "Replaces a file whose content can’t be shown here (binary, large or a link, \(ModelTools.size(Int(bytes)))). Undo can bring it back."))
            case .new?:
                warning(String(localized: "Its content can’t be shown here (binary, large or a link). Uncheck it if you don’t trust it."))
            case nil: EmptyView()
            }
            if shown == change.path, let workspace = agent.workspace {
                Text(workspace.diff(change)).font(.caption.monospaced()).unhyphenated().textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.s)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
                    .transition(.opacity)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(Status.warningInk).fixedSize(horizontal: false, vertical: true)
    }

    private func rowButton(_ change: ChatAgentChange) -> some View {
        Button {
            Motion.animate(Motion.snappy) { shown = shown == change.path ? nil : change.path }
        } label: {
            HStack(spacing: Space.s) {
                Image(systemName: change.kind.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(change.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(change.kind.label).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight: RowSize.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(change.kind.label): \(change.path)")
    }

    private func act(_ work: @escaping @MainActor () async -> Void) {
        working = true
        Task { await work(); working = false }
    }
}
