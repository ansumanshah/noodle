import NoodleCore
import SwiftUI

/// The Disk card's one bar: what uses Noodle's data folder, each part labelled with its size below.
struct StorageBar: View {
    let segments: [StorageUsage.Segment]

    private var shown: [StorageUsage.Segment] { segments.filter { $0.bytes > 0 } }
    private var total: Int64 { max(1, shown.reduce(0) { $0 + $1.bytes }) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            GeometryReader { geo in
                HStack(spacing: Control.hairline) {
                    ForEach(shown, id: \.kind) { s in
                        Rectangle().fill(Self.color(s.kind))
                            .frame(width: max(Control.hairline, geo.size.width * CGFloat(s.bytes) / CGFloat(total)))
                    }
                }
            }
            .frame(height: Space.s)
            .clipShape(Capsule())
            WrapRow(spacing: Space.m) {
                ForEach(shown, id: \.kind) { s in
                    HStack(spacing: Space.xxs) {
                        Circle().fill(Self.color(s.kind)).frame(width: Tile.dot, height: Tile.dot)
                        Text("\(Self.name(s.kind)) \(Fmt.bytes(Int(s.bytes)))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .motion(Motion.snappy, value: segments)
    }

    static func name(_ kind: StorageUsage.Kind) -> String {
        switch kind {
        case .images: String(localized: "Images")
        case .containers: String(localized: "Containers")
        case .volumes: String(localized: "Volumes")
        case .buildCache: String(localized: "Build cache")
        case .models: String(localized: "Models")
        case .unused: String(localized: "Unused")
        case .other: String(localized: "Other files")
        }
    }

    /// Orange is kept for warnings: unused data is a stronger gray than other files.
    static func color(_ kind: StorageUsage.Kind) -> Color {
        switch kind {
        case .unused: Color.secondary.opacity(0.7)
        case .other: Color.secondary.opacity(0.3)
        default: ServicePalette.colors[(StorageUsage.Kind.allCases.firstIndex(of: kind) ?? 0) % ServicePalette.colors.count]
        }
    }
}
