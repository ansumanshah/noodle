import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// Headless pixel rendering for the `*RenderTests` suites. The window is never ordered in, so nothing appears on
/// screen and nothing is fronted. Text is checked with `ViewText`, never read back from pixels.
@MainActor
enum RenderHarness {
    struct Result {
        let image: NSBitmapImageRep
        let png: URL
        let inkRatio: Double
        var pngData: Data { (try? Data(contentsOf: png)) ?? Data() }
    }

    static var outputDir: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }   // app/tests/NoodleAppTests/RenderHarness.swift -> app package root
        return url.appendingPathComponent(".build/render", isDirectory: true)
    }

    /// Renders until the picture holds still (identical for `stableFrames` polls in a row), bounded by `timeout`.
    static func render<V: View>(_ view: V, name: String, size: CGSize = CGSize(width: 900, height: 560),
                                dark: Bool = false, compositeAppKitControls: Bool = true,
                                timeout: Duration = .seconds(5), stableFrames: Int = 3) async -> Result {
        _ = Fixture.home
        let content = view.environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Fixture.locale).environment(\.timeZone, Fixture.timeZone)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance   // this test process only
        window.appearance = appearance
        host.appearance = appearance
        window.contentView = host
        window.setContentSize(size)
        defer { window.contentView = nil; window.close() }

        // Polls only ask whether the picture changed, so they draw at 1x (a quarter of the pixels); the saved frame is 2x.
        var last = capture(host, size: size, dark: dark, compositeAppKitControls: compositeAppKitControls, scale: 1).bitmapBytes
        var same = 0
        let deadline = ContinuousClock.now + timeout
        while same < stableFrames, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))   // lets SwiftUI run tasks and transactions between polls
            let now = capture(host, size: size, dark: dark, compositeAppKitControls: compositeAppKitControls, scale: 1).bitmapBytes
            // Spinners and small looping animations never stop; at 1x they change up to ~1,000 pixels a poll, while
            // content arriving changes tens of thousands. Below the limit counts as still.
            same = changedPixels(now, last) < stillPixelLimit ? same + 1 : 0
            last = now
        }
        let rep = capture(host, size: size, dark: dark, compositeAppKitControls: compositeAppKitControls, scale: 2)
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let png = outputDir.appendingPathComponent(name + (dark ? "-dark" : "") + ".png")
        try? rep.representation(using: .png, properties: [:])?.write(to: png)
        return Result(image: rep, png: png, inkRatio: ink(rep))
    }

    /// Fewer changed pixels than this between two polls counts as a still frame: a spinner or small loop, not new content.
    static let stillPixelLimit = 1_000

    /// RGBA pixels that differ between two captures of the same size; a size change counts as every pixel.
    @_optimize(speed)
    static func changedPixels(_ a: Data, _ b: Data) -> Int {
        guard a.count == b.count else { return Int.max }
        if a == b { return 0 }
        return a.withUnsafeBytes { pa in
            b.withUnsafeBytes { pb in
                let x = pa.bindMemory(to: UInt32.self), y = pb.bindMemory(to: UInt32.self)
                var changed = 0, i = 0
                while i < x.count {
                    if x[i] != y[i] { changed += 1 }
                    i += 1
                }
                return changed
            }
        }
    }

    /// cacheDisplay misses SwiftUI's layer-drawn text, so the layer tree is rendered over the window background.
    private static func capture(_ host: NSHostingView<some View>, size: CGSize, dark: Bool,
                                compositeAppKitControls: Bool, scale: Int) -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            fatalError("The render bitmap could not be allocated")
        }
        rep.size = size   // before the context exists: the context reads the point size
        guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("The render context could not be created") }
        let cg = gc.cgContext
        let level: CGFloat = dark ? 0.15 : 0.985   // WorkspaceStyle.content
        cg.setFillColor(NSColor(white: level, alpha: 1).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        host.layer?.render(in: cg)
        guard compositeAppKitControls else { return rep }
        // Native AppKit controls (text fields, lists, tables) are not part of the layer tree: draw them on top.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
        for view in platformHosts(host) {
            // Text fields already appear in the layer render; cacheDisplay would paint an opaque white box over the control surface.
            let fields = textFields(in: view)
            fields.forEach { $0.isHidden = true }
            defer { fields.forEach { $0.isHidden = false } }
            guard let piece = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: piece)
            let r = host.convert(view.bounds, from: view)
            cg.saveGState()
            cg.translateBy(x: r.minX, y: r.maxY)
            cg.scaleBy(x: 1, y: -1)
            piece.draw(in: CGRect(origin: .zero, size: r.size))
            cg.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func textFields(in v: NSView) -> [NSTextField] {
        v.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? textFields(in: $0) }
    }

    private static func platformHosts(_ v: NSView) -> [NSView] {
        v.subviews.flatMap { sub -> [NSView] in
            String(describing: type(of: sub)).hasPrefix("AppKitPlatformViewHost") ? [sub] : platformHosts(sub)
        }
    }

    /// Pixels whose colour is clearly red or green, so a Start or Stop glyph can be checked without reading source.
    static func tint(_ rep: NSBitmapImageRep) -> (red: Int, green: Int) {
        guard let d = rep.bitmapData else { return (0, 0) }
        var r = 0, g = 0
        let bpp = rep.bitsPerPixel / 8
        for i in 0..<(rep.pixelsWide * rep.pixelsHigh) {
            let p = d + i * bpp
            let (cr, cg, cb) = (Int(p[0]), Int(p[1]), Int(p[2]))
            if cr > 150, cg < 110, cb < 110 { r += 1 }
            if cg > 100, cg > cr + 50, cg > cb + 50 { g += 1 }
        }
        return (r, g)
    }

    /// Share of pixels that differ from the most common colour, so a blank render reads near zero.
    @_optimize(speed)
    static func ink(_ rep: NSBitmapImageRep) -> Double {
        guard let data = rep.bitmapData else { return 0 }
        let n = rep.pixelsWide * rep.pixelsHigh
        precondition(rep.bitsPerPixel == 32)
        // Most adjacent pixels have the same background. Count each run with one dictionary lookup.
        var counts: [UInt32: Int] = [:]
        var color: UInt32 = 0, length = 0
        let width = rep.pixelsWide, height = rep.pixelsHigh
        for row in 0..<height {
            let pixels = UnsafeRawPointer(data + row * rep.bytesPerRow).assumingMemoryBound(to: UInt32.self)
            var x = 0
            while x < width {
                let next = pixels[x] & 0x00ff_ffff
                x += 1
                if next != color {
                    counts[color, default: 0] += length
                    color = next
                    length = 0
                }
                length += 1
            }
        }
        counts[color, default: 0] += length
        return Double(n - (counts.values.max() ?? n)) / Double(max(n, 1))
    }
}

extension NSBitmapImageRep {
    var bitmapBytes: Data { bitmapData.map { Data(bytes: $0, count: bytesPerRow * pixelsHigh) } ?? Data() }
}
