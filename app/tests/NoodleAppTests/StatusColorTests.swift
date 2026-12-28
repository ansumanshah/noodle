import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// Words and buttons people have to read or find on a white card.
@MainActor @Suite struct StatusColorTests {
    private func rgb(_ color: Color, dark: Bool) -> [Double] {
        var out: [Double] = []
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            out = [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init)
        }
        return out
    }

    private func contrast(_ a: [Double], _ b: [Double]) -> Double {
        func light(_ c: [Double]) -> Double {
            let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        let (x, y) = (light(a), light(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test(arguments: [false, true]) func statusWordsAreReadableOnACardAndOnTheirOwnFill(dark: Bool) {
        let card: [Double] = dark ? [0.13, 0.13, 0.13] : [1, 1, 1]
        for tint in [Status.running, Status.stopped, Status.warning] {
            let ink = rgb(Status.ink(tint), dark: dark), base = rgb(tint, dark: dark)
            let filled = zip(card, base).map { $0 * 0.85 + $1 * 0.15 }
            #expect(contrast(ink, card) >= 4.5, "\(tint) on a card, dark: \(dark)")
            #expect(contrast(ink, filled) >= 4.5, "\(tint) on its fill, dark: \(dark)")
        }
        #expect(Status.ink(.primary) == .primary)
    }

    @Test func aNeutralButtonShowsOnAWhiteCard() async throws {
        let size = CGSize(width: 200, height: 80)
        let r = await RenderHarness.render(
            Button("Remove") {}.buttonStyle(.neutralAction).frame(width: size.width, height: size.height).background(.white),
            name: "button-on-white", size: size)
        // Just inside the button's left edge, beside the label, against the card around it.
        let y = r.image.pixelsHigh / 2, middle = r.image.pixelsWide / 2
        let card = try #require(r.image.colorAt(x: 8, y: y)?.usingColorSpace(.sRGB)).greenComponent
        let row = (8..<middle).compactMap { r.image.colorAt(x: $0, y: y)?.usingColorSpace(.sRGB)?.greenComponent }
        let fill = row.filter { $0 < card - 0.03 && $0 > card - 0.2 }.count
        #expect(fill > 12, "\(fill) points of button fill beside the label")
    }
}
