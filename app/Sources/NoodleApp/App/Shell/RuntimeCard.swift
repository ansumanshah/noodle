import SwiftUI

struct RuntimeCard<Rows: View>: View {
    let title: String
    let status: String
    /// Drives the green state; `status` is display text and is never compared.
    let running: Bool
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 5) {
                HStack(alignment: .center, spacing: 5) {
                    Text(title).fontWeight(.semibold).lineLimit(1).fixedSize()
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        StateDot(state: running ? "running" : "exited", size: 6)
                        Text(status).fontWeight(.medium)
                            .foregroundStyle(running ? AnyShapeStyle(Status.runningInk) : AnyShapeStyle(.secondary))
                            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, Space.xs).padding(.vertical, 2)
                    .background((running ? Status.running : Color.secondary).opacity(0.12), in: .capsule)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(status)
            }
            rows
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

struct RuntimeCardRow: View {
    let label: Text
    let value: String

    init(_ label: LocalizedStringKey, _ value: String) { self.label = Text(label); self.value = value }
    /// A name, such as a model or an app, which is never translated.
    init(name: String, _ value: String) { label = Text(verbatim: name); self.value = value }

    var body: some View {
        HStack(spacing: 4) {
            label.foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 2)
            Text(verbatim: value).monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: value))
    }
}
