import SwiftUI

/// A step waiting for Allow or Deny.
struct ChatAgentApprovalCard: View {
    let pending: ChatAgentPending
    let decide: (ModelToolApproval.Decision) -> Void
    @Environment(\.productTone) private var tone

    private var title: LocalizedStringKey {
        switch pending.action {
        case .write: "Write this file in the copy?"
        case .run: "Run this command in the container?"
        case .read, .list: "Allow this step?"
        }
    }

    private var always: String? {
        switch pending.always {
        case .command(let words): String(localized: "Always Allow “\(words.joined(separator: " "))”")
        case .agentWrite: String(localized: "Always Allow Writes")
        default: nil
        }
    }

    private var alwaysHelp: String {
        if case .command = pending.always {
            return String(localized: "Agent won’t ask again for this command in this folder, whatever follows it. Such a command can run any script in the copy. Tools lists what you allowed.")
        }
        return String(localized: "Agent won’t ask again before writing in its copy of this folder. Your folder still changes only when you press Apply. Tools lists what you allowed.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(title, systemImage: "hand.raised").font(.callout.weight(.semibold)).foregroundStyle(tone.ink)
            if case .run = pending.action {
                Text(pending.lines == 1 ? String(localized: "1 line") : String(localized: "\(pending.lines) lines")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(pending.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Status.warningInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MonospacedBox(text: Text(pending.detail), maxHeight: ChatAgentMetrics.detailHeight)
            HStack(spacing: Control.gap) {
                Button(pending.always == nil ? "Allow" : "Allow Once") { decide(.once) }.buttonStyle(.neutralAction).keyboardShortcut(.defaultAction)
                if let always { Button(always) { decide(.always) }.buttonStyle(.neutralAction).lineLimit(1).truncationMode(.middle).help(alwaysHelp) }
                Spacer(minLength: 0)
                Button("Deny") { decide(.deny) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .frame(height: Control.height).contentShape(Rectangle())
            }
        }
        .cardSurface(tinted: true)
        .accessibilityElement(children: .contain)
    }
}

enum ChatAgentMetrics {
    /// Command, diff and output boxes scroll past this height.
    static let detailHeight: CGFloat = 140
}
