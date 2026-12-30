import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// AppKit shares the current text input context between field editors in this process.
@MainActor @Suite(.serialized) struct DataFilterWindowTests {
    /// Use AppKit's field editor in a window that is never brought on screen.
    @Test func editingATableFilterUpdatesItsDestinationBeforeReturn() async throws {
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

    @Test func acceptingATableQuestionMovesTypingFromFilterToChat() async throws {
        _ = NSApplication.shared
        let store = DataDemo.workspace(.row)
        let browser = try #require(store.workspace.current?.browser)
        store.workspace.side = nil
        store.chat.onDevice = true
        let host = NSHostingView(rootView: DataWorkspacePage(store: store))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        window.orderBack(nil)
        try #require(try await waitUntil(timeout: .seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return editor(in: host) != nil
        })
        let filter = try #require(editor(in: host))
        try #require(window.makeFirstResponder(filter))
        await Task.yield()
        let question = try #require(store.chatQuestion)
        store.fillChat(question)
        let editingChat = try await waitUntil(timeout: .seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return (window.firstResponder as? NSTextView)?.string == question
        }
        try #require(editingChat)
        let text = try #require(window.firstResponder as? NSTextView)
        text.insertText(" please", replacementRange: NSRange(location: question.utf16.count, length: 0))
        await Task.yield()
        #expect(store.chat.text == question + " please" && browser.words.isEmpty)
        #expect(store.chat.turns.isEmpty)
    }
}

@MainActor private func editor(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    return view.subviews.lazy.compactMap { editor(in: $0) }.first
}
