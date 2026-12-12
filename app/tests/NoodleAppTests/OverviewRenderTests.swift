import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// The Overview draws with the demo daemon: light, dark, narrow, trouble, empty, and frames of the attention row.
/// Window renders use the 3:2 aspect of the design references. What it shows is `ShellContentTests`.
extension RenderTests.PageRenderTests {
    private func shot(_ view: some View, _ name: String, size: CGSize = CGSize(width: 1080, height: 720), dark: Bool = false) async {
        let r = await RenderHarness.render(view, name: "overview-" + name, size: size, dark: dark)
        #expect(r.inkRatio > 0.02, "overview-\(name) rendered blank: \(r.png.path)")
    }

    @Test func overviewDraws() async {
        let env = await Fixture.loaded()
        env.nav.route = .overview
        await shot(RootView(env: env), "light")
        await shot(RootView(env: env), "dark", dark: true)
        await shot(OverviewPage(env: env), "narrow", size: CGSize(width: 420, height: 1100))
        env.containers.actionError = "Port 5432 is already in use"
        await shot(OverviewPage(env: env), "action-error")
        env.containers.actionError = nil
        env.containers.apply(env.containers.items + OverviewFixtures.trouble)
        await shot(RootView(env: env), "trouble")
        env.containers.apply([])
        env.images.apply([])
        await shot(OverviewPage(env: env), "empty", size: CGSize(width: 760, height: 480))
    }

    // MARK: frames

    /// Renders the attention row appearing and leaving. Frames go to `app/.build/render/overview-frames/`.
    /// Every frame must be written, and the held frame must differ from both the frame before the row
    /// appeared and the frame after it left, so a page that never changes cannot pass.
    @Test func attentionFrames() async throws {
        let env = await Fixture.loaded()
        let full = env.containers.items
        let without = full.filter { $0.name != "shop-worker-1" }
        #expect(without.count < full.count, "the demo has no shop-worker-1 to make an attention row appear")
        env.containers.apply(without)
        let host = NSHostingView(rootView: OverviewPage(env: env))
        let size = CGSize(width: 760, height: 420)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        let dir = RenderHarness.outputDir.appendingPathComponent("overview-frames", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await settle(host, size, dir.appendingPathComponent("appear-0.png"))
        var written: [String: Data] = [:]
        func capture(_ name: String) throws {
            let url = dir.appendingPathComponent(name + ".png")
            try save(host, size, url)
            written[name] = try Data(contentsOf: url)
        }
        try capture("appear-0")
        env.containers.apply(full)
        var elapsed = 0
        for (index, ms) in [30, 90, 180, 400].enumerated() {
            try await Task.sleep(for: .milliseconds(ms - elapsed)); elapsed = ms
            try capture("appear-\(index + 1)")
        }
        try await settle(host, size, dir.appendingPathComponent("hold.png"))
        try capture("hold")
        env.containers.apply(without)
        elapsed = 0
        for (index, ms) in [30, 90, 180, 400].enumerated() {
            try await Task.sleep(for: .milliseconds(ms - elapsed)); elapsed = ms
            try capture("leave-\(index + 1)")
        }
        window.contentView = nil
        window.close()
        #expect(written.count == 10, "expected 10 frames, wrote \(written.keys.sorted())")
        #expect(written.values.allSatisfy { !$0.isEmpty }, "an empty frame was written")
        #expect(written["hold"] != written["appear-0"], "the attention row never appeared")
        #expect(written["leave-4"] != written["hold"], "the attention row never left")
    }

    /// Polls until two captures 50 ms apart match, so the page has finished loading and moving.
    private func settle(_ host: NSView, _ size: CGSize, _ url: URL) async throws {
        var last = Data()
        let settled = try await waitUntil(timeout: .seconds(15), poll: .milliseconds(50)) {
            try save(host, size, url)
            let now = try Data(contentsOf: url)
            defer { last = now }
            return now == last
        }
        #expect(settled, "the overview never stopped changing")
    }

    private func save(_ host: NSView, _ size: CGSize, _ url: URL) throws {
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        let cg = try #require(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        cg.setFillColor(NSColor(white: 0.985, alpha: 1).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        cg.translateBy(x: 0, y: size.height); cg.scaleBy(x: 1, y: -1)
        (host.layer?.presentation() ?? host.layer)?.render(in: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
