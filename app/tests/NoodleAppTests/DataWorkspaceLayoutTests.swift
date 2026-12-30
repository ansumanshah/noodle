import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataWorkspaceLayoutTests {
    @Test(arguments: [CGFloat(480), CGFloat(900)])
    func chatNeverCoversTheTableOrANewQuery(width: CGFloat) async throws {
        _ = NSApplication.shared
        let store = DataDemo.workspace(.chat)
        let view = DataWorkspacePage(store: store).frame(width: width, height: 500)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        let wide = width >= DataPane.besideFrom
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            if hasGrid(host) == wide { break }
        }
        #expect(store.workspace.side == .chat)
        #expect(hasGrid(host) == wide)
        store.workspace.newQuery()
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            if !wide && store.workspace.side == nil { break }
        }
        #expect(store.workspace.side == (wide ? .chat : nil))
        #expect(store.workspace.current?.console != nil)
    }

    @Test func chatRevealsItsNewestAnswer() async throws {
        _ = NSApplication.shared
        let store = DataDemo.workspace(.chat)
        let host = NSHostingView(rootView: DataChatView(store: store).frame(width: DataPane.sideWidth, height: 380))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: DataPane.sideWidth, height: 380),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        func transcript(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.height > Control.height * 2 { return scroll }
            return view.subviews.lazy.compactMap { transcript(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(transcript(in: host))
        let turns = (1...5).map { DataChat.Turn(question: "Question \($0)", answer: DataDemo.overview[2]) }
        store.chat.fill(turns)
        let visible = try await waitUntil(timeout: .seconds(2)) {
            host.layoutSubtreeIfNeeded()
            guard let document = scroll.documentView, document.bounds.height > scroll.bounds.height else { return false }
            return abs(document.visibleRect.maxY - document.bounds.maxY) <= 1
        }
        #expect(visible)
    }

    private func hasGrid(_ view: NSView) -> Bool {
        if let table = view as? NSTableView, table.accessibilityLabel() == "payments" { return true }
        return view.subviews.contains { hasGrid($0) }
    }
}
