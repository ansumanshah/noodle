import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

extension DataExportTests {
    /// NOODLE_DATA_WINDOW=export uses the throwaway SQLite file without touching the general pasteboard.
    func checkWindow(_ store: DataStore, _ console: DataConsole) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: DataWorkspacePage(store: store).environment(\.productTone, Route.data.tone))
        window.contentView = host
        window.setContentSize(WorkspaceStyle.defaultWindowSize)
        window.orderBack(nil)
        try #require(window.isVisible)

        func grid(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews { if let found = grid(child) { return found } }
            return nil
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while grid(host)?.numberOfRows != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let table = try #require(grid(host))
        try #require(table.numberOfRows == 2)
        table.selectRowIndexes([1], byExtendingSelection: false)
        try #require(console.selected == 1)
        try await Task.sleep(for: .milliseconds(150))
        window.displayIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let png = try #require(image.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: RenderHarness.outputDir, withIntermediateDirectories: true)
        try png.write(to: RenderHarness.outputDir.appendingPathComponent("query-export.png"))
        table.deselectAll(nil)
        #expect(console.selected == nil)
    }
}
