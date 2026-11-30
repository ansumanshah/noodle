import SwiftUI

/// A tiny chart of the footer's recent samples, values 0...1, oldest on the left. Drawn in one Canvas pass with no
/// animation, so a new sample replaces the old picture instead of growing into it.
struct FooterSparkline: View {
    enum Style { case bars, line }
    let values: [Double]
    let style: Style

    /// Bars rise from zero up to the busiest sample (at least a quarter, so idle stays low); the line spans its own
    /// range (at least a tenth), so a slow memory drift still shows a shape. The number beside it carries the value.
    private var scale: ClosedRange<Double> {
        switch style {
        case .bars: return 0...max(values.max() ?? 0, 0.25)
        case .line:
            let low = values.min() ?? 0, high = values.max() ?? 0
            let pad = max(0.1 - (high - low), 0) / 2
            return (low - pad)...(high + pad)
        }
    }

    var body: some View {
        let range = scale, values = values, style = style
        Canvas { context, size in
            let slot = size.width / CGFloat(HostStats.historyLength)
            // Right-aligned: a short history fills in from the newest end.
            let start = CGFloat(HostStats.historyLength - values.count) * slot
            let points = values.enumerated().map { index, value in
                let share = min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
                return CGPoint(x: start + (CGFloat(index) + 0.5) * slot, y: size.height * (1 - CGFloat(share)))
            }
            switch style {
            case .bars:
                var bars = Path()
                for point in points {
                    let height = max(size.height - point.y, Control.hairline * 2)
                    bars.addRect(CGRect(x: point.x - slot * 0.35, y: size.height - height, width: slot * 0.7, height: height))
                }
                context.fill(bars, with: .style(.secondary))
            case .line:
                var line = Path()
                line.addLines(points)
                context.stroke(line, with: .style(.secondary), lineWidth: Control.ring)
            }
        }
        .frame(width: Tile.spark.width, height: Tile.spark.height)
        .accessibilityHidden(true)
    }
}

/// The disk capacity bar: the used share filled over a faint track.
struct FooterMeter: View {
    let share: Double

    var body: some View {
        Capsule().fill(.quaternary)
            .overlay(alignment: .leading) {
                Capsule().fill(.secondary).frame(width: Tile.meter.width * min(max(share, 0), 1))
            }
            .frame(width: Tile.meter.width, height: Tile.meter.height)
            .accessibilityHidden(true)
    }
}
