import NoodleRunners
import SwiftUI

/// A suggestion: what and why, the exact diff, and Apply (which writes only that change).
struct WorkflowSuggestionRow: View {
    let item: WorkflowSuggestionItem
    let disabled: Bool
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(item.title).font(.headline)
                    Text(item.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Apply", action: apply).buttonStyle(.neutralAction).disabled(disabled)
                    .accessibilityLabel("Apply \(item.title)")
            }
            WorkflowDiffText(diff: item.diff)
        }
    }
}

/// A unified diff, added lines green and removed lines red, headers dimmed.
struct WorkflowDiffText: View {
    let diff: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : String(line)).foregroundStyle(color(line))
            }
        }
        .font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
        .padding(Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: Radius.control))
    }

    private func color(_ line: Substring) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") { return .secondary }
        if line.hasPrefix("+") { return Status.runningInk }
        if line.hasPrefix("-") { return Status.stoppedInk }
        return .primary
    }
}

/// Check or run output. Plan lines carry a real, mocked or skipped mark, so a green local run is not read as a full one.
struct WorkflowRunLog: View {
    let lines: [String]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: Space.xs) {
                    if let mark = WorkflowsModel.mark(line) {
                        Image(systemName: symbol(mark)).foregroundStyle(tint(mark)).accessibilityLabel(word(mark))
                    }
                    Text(line).foregroundStyle(WorkflowsModel.mark(line) == .skipped ? .secondary : .primary)
                }
            }
        }
        .font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
        .padding(Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: Radius.control))
    }

    private func word(_ mark: WorkflowMockPlan.Mark) -> String {
        switch mark {
        case .real: String(localized: "real")
        case .mocked: String(localized: "mocked")
        case .skipped: String(localized: "skipped")
        }
    }

    private func symbol(_ mark: WorkflowMockPlan.Mark) -> String {
        switch mark {
        case .real: "checkmark.circle"
        case .mocked: "theatermasks"
        case .skipped: "forward"
        }
    }

    private func tint(_ mark: WorkflowMockPlan.Mark) -> Color {
        switch mark {
        case .real: Status.runningInk
        case .mocked: Status.warningInk
        case .skipped: .secondary
        }
    }
}
