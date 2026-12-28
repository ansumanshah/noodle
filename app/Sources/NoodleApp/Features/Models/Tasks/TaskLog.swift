import SwiftUI

/// Monospaced lines in a scrolling box: what a task did, or its changes.
struct TaskLog: View {
    let text: AttributedString

    init(lines: [String]) { text = AttributedString(lines.joined(separator: "\n")) }
    init(diff: AttributedString) { text = diff }

    var body: some View {
        MonospacedBox(text: Text(text), maxHeight: ToolServerMetrics.logHeight * 2, fromEnd: true)
    }

    /// A patch with added lines on green and removed lines on red: coloured letters would be too faint in light mode. The
    /// plus and minus signs stay, so the colour is never the only sign.
    nonisolated static func coloured(_ patch: String) -> AttributedString {
        var out = AttributedString(), inHunk = false
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") { inHunk = false } else if line.hasPrefix("@@") { inHunk = true }
            var piece = AttributedString(line)
            if inHunk, line.utf8.first == UInt8(ascii: "+") { piece.backgroundColor = Status.running.opacity(0.18) }
            if inHunk, line.utf8.first == UInt8(ascii: "-") { piece.backgroundColor = Status.error.opacity(0.18) }
            if !inHunk || line.hasPrefix("@@") { piece.foregroundColor = .secondary }
            if !out.characters.isEmpty { out += AttributedString("\n") }
            out += piece
        }
        return out
    }
}
