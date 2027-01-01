import NoodleCore
import NoodleData
import SwiftUI

/// A query above, what it found below.
struct DataQueryView: View {
    let store: DataStore
    @Bindable var console: DataConsole
    @Environment(\.productTone) private var tone

    var body: some View {
        VStack(spacing: 0) {
            SQLEditor(text: $console.text).frame(height: DataPane.editorHeight)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: Radius.card, style: .continuous))
                .padding(.horizontal, Space.page).padding(.top, Space.xs)
            HStack(spacing: Space.s) {
                if console.isRunning { Button("Stop") { console.stop() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction) } else {
                    Button("Run on \(store.title)") { store.run(console) }.buttonStyle(.primaryAction).keyboardShortcut(.return, modifiers: .command)
                        .disabled(console.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).help("Run (⌘↩)")
                }
                if store.workspace.side != .chat {
                    Button("Open Chat", systemImage: "bubble.left") { store.workspace.side = .chat }.buttonStyle(.neutralAction)
                }
                Spacer(minLength: 0)
                if console.showsPreviousResult {
                    Text("Previous result").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Space.page).padding(.vertical, Space.s)
            if let problem = console.problem { ErrorBanner(message: problem) { console.problem = nil } }
            if let output = console.output, let title = console.resultTitle {
                let titles = console.columnTitles
                let columns = output.columns.indices.map { i in (titles[i], output.rows.prefix(20).allSatisfy { $0[i].isNull || $0[i].double != nil && $0[i].string == nil }) }
                RowGrid(name: title, columns: columns.indices.map { .init(name: columns[$0].0, tip: output.columns[$0], isNumber: columns[$0].1, sorts: false) }, count: output.rows.count, round: console.round,
                        cell: { row, i in .init(output.rows[row][i], .init(name: columns[i].0, type: "", kind: columns[i].1 ? .number : .text)) },
                        selected: console.selected, tone: tone, select: { console.selected = $0 })
                    .opacity(console.isRunning ? 0.5 : 1)
                HStack(spacing: Space.s) {
                    Text(Self.said(output)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer(minLength: 0)
                    if console.hasCurrentResult {
                        QueryActions(store: store, console: console).id(console.round)
                    }
                }
                .font(.callout)
                .padding(.horizontal, Space.page).padding(.vertical, Space.s)
            } else {
                Text("What the query finds shows here. Noodle only reads, so a query that would change data is refused.").font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: DataMetrics.readingWidth).frame(maxHeight: .infinity).padding(Space.page)
            }
        }
        .motion(Motion.standard, value: console.isRunning)
        .motion(Motion.standard, value: console.showsPreviousResult)
    }

    static func said(_ output: DataConsole.Output) -> String {
        let time = output.seconds < 1 ? String(localized: "\(String(Int((output.seconds * 1000).rounded()))) ms") : String(localized: "\(output.seconds.formatted(.number.precision(.fractionLength(1)))) s")
        let rows = output.isCut ? String(localized: "first \(output.rows.count.formatted()) rows") : output.rows.count == 1 ? String(localized: "1 row") : String(localized: "\(output.rows.count.formatted()) rows")
        return "\(rows), \(time)"
    }
}

private extension JSONValue { var isNull: Bool { if case .null = self { true } else { false } } }
