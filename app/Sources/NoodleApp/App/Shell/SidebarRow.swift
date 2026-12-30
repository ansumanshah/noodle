import SwiftUI

struct SidebarRow: View {
    let title: String
    let symbol: String
    let tone: WorkspaceStyle.Tone
    let selected: Bool
    var nested = false
    var badge: String?
    var detail: String?
    /// In a narrow sidebar, drop the badge and use this title without changing the spoken label.
    var compactTitle: String?
    let select: () -> Void

    // The native sidebar already contributes a panel inset on each side.
    static let insets = EdgeInsets(top: 0, leading: Space.xxs, bottom: 0, trailing: Space.xxs)

    var body: some View {
        Button(action: select) {
            Group {
                if let compactTitle {
                    ViewThatFits(in: .horizontal) {
                        label(title, badge: badge)
                        label(compactTitle, badge: nil)
                    }
                } else {
                    label(title, badge: badge)
                }
            }
            .foregroundStyle(selected ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: nested ? RowSize.height : Control.height, alignment: .leading)
            .padding(.leading, nested ? Space.l : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(Self.insets)
        .listRowBackground(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .fill(selected ? tone.soft : .clear).padding(.horizontal, Space.s))
        .motion(Motion.snappy, value: selected)
        .motion(Motion.snappy, value: badge)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private func label(_ text: String, badge: String?) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: nested ? 12 : 14, weight: .medium))
                // Neutral until selected; only the selected row carries its product colour.
                .foregroundStyle(selected ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.secondary))
                .symbolVariant(selected ? .fill : .none)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 19)
                .accessibilityHidden(true)
            Text(text)
                .font(.body.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: badge == nil ? 0 : Space.xxs)
            if let badge {
                Text(badge).font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(selected ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, Space.xs).padding(.vertical, 1)
                    .background(selected ? AnyShapeStyle(tone.soft) : AnyShapeStyle(.quaternary), in: Capsule())
                    .fixedSize()
                    .contentTransition(.numericText())
                    .accessibilityHidden(true)
            }
        }
    }
}
