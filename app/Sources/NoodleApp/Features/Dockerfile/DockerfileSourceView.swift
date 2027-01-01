import SwiftUI
import NoodleCore

/// The file, read-only, with line numbers. Lines with a suggestion carry a dot; the selected one is tinted.
struct DockerfileSourceView: View {
    let store: DockerfileStore
    @AppStorage("terminalTheme") private var theme = "github"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.productTone) private var tone

    var body: some View {
        let palette = (TerminalTheme(rawValue: theme) ?? .github).palette(dark: scheme == .dark)
        let flagged = Set(store.findings.compactMap(\.line))
        let digits = String(store.lines.count).count
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(store.lines.enumerated()), id: \.offset) { index, line in
                        row(number: index + 1, line: line, digits: digits, flagged: flagged.contains(index + 1), palette: palette)
                    }
                }
                .padding(.vertical, Space.s)
                .font(.callout.monospaced()).unhyphenated()
                .textSelection(.enabled)
            }
            .defaultScrollAnchor(.topLeading)
            .onChange(of: store.selectedLine) { _, line in
                guard let line else { return }
                Motion.animate(Motion.standard) { proxy.scrollTo(line, anchor: .center) }
            }
        }
        .accessibilityLabel(Text("Dockerfile text"))
    }

    private func row(number: Int, line: String, digits: Int, flagged: Bool, palette: TerminalPalette) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Circle().fill(flagged ? tone.base : .clear).frame(width: Tile.dot, height: Tile.dot)
                .accessibilityHidden(true)
            Text(String(number).leftPadded(to: digits)).foregroundStyle(.tertiary).monospacedDigit().fixedSize()
                .accessibilityLabel(Text("Line \(number)"))
            Text(DockerfileSyntax.highlight(line, palette: palette)).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, Space.panel)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(store.selectedLine == number ? tone.soft : .clear)
        .id(number)
    }
}

private extension String {
    func leftPadded(to width: Int) -> String { String(repeating: " ", count: max(0, width - count)) + self }
}
