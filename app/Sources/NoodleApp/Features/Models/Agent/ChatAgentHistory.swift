import SwiftUI

extension ChatAgentChange.Kind {
    var symbol: String {
        switch self {
        case .added: "plus.square"
        case .modified: "pencil"
        case .deleted: "minus.square"
        }
    }

    var label: String {
        switch self {
        case .added: String(localized: "Added")
        case .modified: String(localized: "Changed")
        case .deleted: String(localized: "Deleted")
        }
    }
}

/// What the last Apply, Undo or Apply Again did, with the button that takes it back.
struct ChatAgentReport: View {
    let agent: ChatAgentSession
    let report: ChatAgentApplyReport
    var showsButton = true
    private static let shownSkips = 6

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if !report.applied.isEmpty {
                HStack(spacing: Control.gap) {
                    Label(title, systemImage: report.step == .undone ? "arrow.uturn.backward.circle" : "checkmark.circle")
                        .font(.caption).contentTransition(.opacity)
                    Spacer(minLength: 0)
                    if showsButton, let id = report.record { ChatAgentUndoButton(agent: agent, id: id, undone: report.step == .undone) }
                }
            }
            if !report.trashed.isEmpty {
                Label("Moved to the Trash: \(report.trashed.joined(separator: ", "))", systemImage: "trash").font(.caption)
                    .lineLimit(3).help(report.trashed.joined(separator: "\n"))
            }
            if let problem = report.problem { warning(problem) }
            ForEach(report.skipped.prefix(Self.shownSkips), id: \.path) { item in warning("\(item.path): \(item.reason)") }
            if report.skipped.count > Self.shownSkips {
                warning(String(localized: "\(report.skipped.count - Self.shownSkips) more files were left alone."))
                    .help(report.skipped.dropFirst(Self.shownSkips).map { "\($0.path): \($0.reason)" }.joined(separator: "\n"))
            }
        }
    }

    private var title: String {
        let count = report.applied.count
        return switch report.step {
        case .applied: count == 1 ? String(localized: "Applied 1 file. Nothing was committed.")
            : String(localized: "Applied \(count) files. Nothing was committed.")
        case .undone: count == 1 ? String(localized: "Put 1 file back the way it was.")
            : String(localized: "Put \(count) files back the way they were.")
        case .appliedAgain: count == 1 ? String(localized: "Applied 1 file again.") : String(localized: "Applied \(count) files again.")
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption)
            .foregroundStyle(Status.warningInk).fixedSize(horizontal: false, vertical: true)
    }
}

struct ChatAgentUndoButton: View {
    let agent: ChatAgentSession
    let id: UUID
    let undone: Bool

    var body: some View {
        Button(undone ? "Apply Again" : "Undo") { Task { await agent.restore(id, undo: !undone) } }
            .buttonStyle(.neutralAction).disabled(agent.changingFolder)
            .help(undone ? "Puts the agent’s version of these files back" : "Puts your old version of these files back")
    }
}

/// Every Apply that can still be undone, newest first. Selecting one lists its files.
struct ChatAgentHistory: View {
    let agent: ChatAgentSession
    @State private var selected: UUID?
    private static let shownFiles = 200

    init(agent: ChatAgentSession, selected: UUID? = nil) {
        self.agent = agent
        _selected = State(initialValue: selected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Changes Agent applied").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) { ForEach(agent.applied) { row($0) } }
            }
            .frame(maxHeight: Control.listPopover.height)
            .fixedSize(horizontal: false, vertical: true)
            Text("Both versions of each file stay on this Mac for \(ChatAgentUndoStore.days) days. A file you edited since is left as it is.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.panel)
        .frame(width: Control.listPopover.width)
        .motion(Motion.standard, value: selected)
        .motion(Motion.standard, value: agent.applied)
    }

    private func row(_ item: ChatAgentApplied) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.m) {
                HStack(spacing: Space.s) {
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.folderName).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Text(subtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .selectableRow(selected: selected == item.id) { selected = selected == item.id ? nil : item.id }
                .help(item.folder)
                // Both when only some files were undone, so neither half is stuck.
                if item.undoneCount < item.files.count { ChatAgentUndoButton(agent: agent, id: item.id, undone: false) }
                if item.isUndone { ChatAgentUndoButton(agent: agent, id: item.id, undone: true) }
            }
            if selected == item.id { files(item).transition(.opacity) }
            if let report = agent.report, report.record == item.id, report.step != .applied {
                ChatAgentReport(agent: agent, report: report, showsButton: false).padding(.horizontal, Space.s).transition(.opacity)
            }
        }
    }

    private func subtitle(_ item: ChatAgentApplied) -> String {
        let files = item.files.count == 1 ? String(localized: "1 file") : String(localized: "\(item.files.count) files")
        let when = item.date.formatted(.relative(presentation: .named))
        guard item.isUndone else { return "\(files) · \(when)" }
        return item.undoneCount == item.files.count ? String(localized: "\(files) · \(when) · undone")
            : String(localized: "\(files) · \(when) · \(item.undoneCount) undone")
    }

    private func files(_ item: ChatAgentApplied) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxs) {
                ForEach(item.files.prefix(Self.shownFiles), id: \.slot) { file in
                    HStack(spacing: Space.s) {
                        Image(systemName: file.kind.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(file.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(file.kind.label).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if item.files.count > Self.shownFiles {
                    Text("and \(item.files.count - Self.shownFiles) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(Space.s)
        }
        .frame(maxHeight: ChatAgentMetrics.detailHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
    }
}
