import AppKit
import Testing
@testable import NoodleApp

@MainActor @Suite struct WorkspaceWindowTests {
    @Test func theHeaderSharesTheWindowButtonRow() async throws {
        _ = NSApplication.shared
        let env = Fixture.env()
        env.nav.route = .tables
        let window = BackgroundMainWindow.makeWindow(env: env)
        defer { window.close() }
        window.orderBack(nil)
        let host = try #require(window.contentView)
        for _ in 0..<20 where window.toolbar == nil {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        host.layoutSubtreeIfNeeded()
        #expect(window.titlebarAppearsTransparent)
        let split = try #require(workspaceSplit(in: host))
        let close = try #require(window.standardWindowButton(.closeButton))
        let closeY = close.convert(close.bounds, to: nil).midY
        let headerY = split.convert(split.bounds, to: nil).maxY - WindowToolbar.height / 2
        #expect(abs(headerY - closeY) <= 1)
    }

    private func workspaceSplit(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView, split.isVertical { return split }
        for child in view.subviews {
            if let split = workspaceSplit(in: child) { return split }
        }
        return nil
    }
}
