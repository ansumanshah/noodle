import SwiftUI
import AppKit

/// A key and a value in SF Mono with a copy button. The check mark is the confirmation.
struct CopyRow: View {
    let label: String
    let value: String
    /// Whole phrases, for the button and for the context menu.
    let copyLabel: String
    let menuLabel: String
    /// Shell commands get syntax colours.
    var isCommand = false
    @State private var copied = false
    @State private var hovering = false
    @FocusState private var focused: Bool
    @AppStorage("terminalTheme") private var theme = "github"
    @Environment(\.colorScheme) private var scheme

    /// Under this width the label sits above the value, so a long command, address or path gets the full line.
    @State private var stacked = false
    nonisolated private static let stackedWidth: CGFloat = 300

    var body: some View {
        HStack(spacing: 12) {
            if stacked {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    valueView
                }
            } else {
                Text(label).foregroundStyle(.secondary).lineLimit(1).frame(width: 110, alignment: .leading)
                valueView
            }
            Spacer(minLength: 8)
            Button { copy() } label: {
                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc").symbolRenderingMode(.monochrome)
            }
                .buttonStyle(.borderless).hoverFill()
                .foregroundStyle(copied ? Status.runningInk : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .help(copyLabel).accessibilityLabel(copyLabel)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.stackedWidth } action: { stacked = $0 }
        .frame(minHeight: 24)
        .padding(.horizontal, Space.panel).padding(.vertical, Space.s + 2)
        .background(hovering ? Color.primary.opacity(0.04) : .clear)
        .focused($focused)
        .onHover { hovering = $0; if !$0 { copied = false } }
        .onChange(of: value) { copied = false }
        .onChange(of: focused) { if !focused { copied = false } }
        .motion(Motion.snappy, value: copied)
        .autoReset($copied, to: false)
        .motion(Motion.snappy, value: hovering)
        .contextMenu { Button(menuLabel) { copy() } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(value)")
    }

    /// One line in every row. Middle truncation keeps both ends of a command, address or path; selecting the text
    /// or the copy button takes the full value, and the tooltip shows it.
    @ViewBuilder private var valueView: some View {
        let text = isCommand
            ? Text(CommandHighlight.text(value, palette: (TerminalTheme(rawValue: theme) ?? .github).palette(dark: scheme == .dark)))
            : Text(value)
        text.font(stacked ? .callout.monospaced() : .body.monospaced()).unhyphenated().textSelection(.enabled)
            .lineLimit(1).truncationMode(.middle).help(value)
    }

    private func copy() {
        copyToPasteboard(value)
        copied = true
    }
}
