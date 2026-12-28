import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// Use AppKit's field editor in a window that is never brought on screen.
@MainActor @Test func editingATableFilterUpdatesItsDestinationBeforeReturn() async throws {
    _ = Fixture.home
    let data = DataDemo.workspace(.chat)
    let browser = try #require(data.workspace.current?.browser)
    let view = DataTableView(store: data, browser: browser)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil; window.close() }
    host.layoutSubtreeIfNeeded()
    func editor(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for child in view.subviews { if let found = editor(in: child) { return found } }
        return nil
    }
    let field = try #require(editor(in: host))
    try #require(window.makeFirstResponder(field))
    let text = try #require(field.currentEditor() as? NSTextView)
    text.insertText("failed", replacementRange: text.selectedRange())
    await Task.yield()
    #expect(browser.words == "failed")
    ViewText(view, "Local filter").expect(shows: ["On this Mac"])
    text.insertText(" last week", replacementRange: text.selectedRange())
    await Task.yield()
    #expect(browser.words == "failed last week")
    ViewText(view, "Demo filter").expect(shows: ["Example filter. Nothing is sent."], hides: ["On this Mac"])
}
