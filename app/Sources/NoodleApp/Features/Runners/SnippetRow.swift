import NoodleRunners
import SwiftUI

/// A line to paste into a workflow, with a copy button.
struct SnippetRow: View {
    let label: String
    let text: String
    /// What VoiceOver calls the copy button, so two rows do not share a name.
    let copyName: String
    @State private var copied = false
    var body: some View {
        HStack(spacing: Space.s) {
            Text(label)
            Spacer()
            HStack(spacing: Space.s) {
                Text(text).font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    copyToPasteboard(text)
                    copied = true
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(copied ? Status.runningInk : Color.secondary).hoverFill()
                .contentTransition(.symbolEffect(.replace))
                .accessibilityLabel(copied ? "Copied" : "Copy \(copyName)")
            }
        }
        .autoReset($copied, to: false)
    }
}
