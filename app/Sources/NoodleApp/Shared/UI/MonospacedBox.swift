import SwiftUI

/// Selectable monospaced text that takes its own height up to `maxHeight`, then scrolls. `fromEnd` opens at the last line, for logs.
struct MonospacedBox: View {
    let text: Text
    let maxHeight: CGFloat
    var fromEnd = false

    var body: some View {
        ScrollView {
            text.font(.caption.monospaced()).unhyphenated().textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(Space.s)
        }
        .defaultScrollAnchor(fromEnd ? .bottom : nil)
        .frame(maxHeight: maxHeight).fixedSize(horizontal: false, vertical: true)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
    }
}
