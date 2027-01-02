import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// Selected rows use the page's tone, and only the selected rows.
@MainActor @Suite(.serialized) struct ToneSelectionTests {
    @Observable final class Picks { var ids: Set<Int> = [] }

    private struct Rows: View {
        @Bindable var picks: Picks
        var body: some View {
            List(selection: $picks.ids) { ForEach(0 ..< 4, id: \.self) { Text("Row \($0)").tag($0) } }
                .toneSelection(picks.ids)
        }
    }

    @Test func theFillFollowsTheSelectionAndTheSystemHighlightIsOff() async throws {
        _ = NSApplication.shared
        let picks = Picks()
        let host = NSHostingView(rootView: Rows(picks: picks))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        for wanted: Set<Int> in [[1], [0, 2], []] {
            picks.ids = wanted
            var seen = ""
            try #require(try await waitUntil(timeout: .seconds(2)) {
                host.layoutSubtreeIfNeeded()
                guard let table = table(in: host) else { seen = "no table"; return false }
                seen = "highlight \(table.selectionHighlightStyle.rawValue), selected \(Array(table.selectedRowIndexes)), filled \(filled(table).sorted())"
                return table.selectionHighlightStyle == .none && table.selectedRowIndexes.count == wanted.count
                    && filled(table) == Set(table.selectedRowIndexes)
            }, "wanted \(wanted.sorted()): \(seen)")
        }
    }

    private func filled(_ table: NSTableView) -> Set<Int> {
        var rows: Set<Int> = []
        table.enumerateAvailableRowViews { row, index in
            if row.subviews.contains(where: { $0 is ToneSelectionFill }) { rows.insert(index) }
        }
        return rows
    }

    private func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
    }
}
