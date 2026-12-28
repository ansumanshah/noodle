import AppKit
import Testing

@MainActor @Suite struct RenderHarnessTests {
    @Test func inkCountsRGBRunsAcrossRowsAndIgnoresPaddingAndAlpha() throws {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 32, bitsPerPixel: 32))
        let data = try #require(rep.bitmapData)
        // Six blue pixels in separate runs. Padding is a different color.
        for y in 0..<2 {
            for x in 0..<8 {
                let p = data + y * rep.bytesPerRow + x * 4
                p[0] = x >= 4 ? 40 : 0
                p[1] = 0
                p[2] = x == 2 ? 0 : 20
                p[3] = UInt8(100 + x)
            }
        }
        #expect(RenderHarness.ink(rep) == 0.25)
    }

    @Test func framesCompareEveryChannelAndCountPixelsOnce() {
        let a = Data(repeating: 0, count: 64)
        var b = a
        #expect(RenderHarness.changedPixels(a, b) == 0)
        b[0] = 2
        b[2] = 8
        b[63] = 1
        #expect(RenderHarness.changedPixels(a, b) == 2)
        #expect(RenderHarness.changedPixels(a, Data()) == Int.max)
    }
}
