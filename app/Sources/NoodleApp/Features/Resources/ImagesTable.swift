import SwiftUI

/// The Images list. A repository row's name expands it in place, like a Compose project header; Right and Left arrow
/// expand and collapse the selected repositories. Selecting a repository selects its tags for Delete.
struct ImagesTable: View {
    let rows: [ImageRow]
    @Binding var selection: Set<String>
    @Binding var narrow: Bool
    @Binding var grouped: Bool
    let compact: Bool
    /// Ids to expand (true), collapse (false) or flip (nil).
    let toggle: ([String], Bool?) -> Void
    let confirm: ([String]) -> Void
    /// The image glyph's size, as the list has always drawn it.
    private static let glyph: CGFloat = 20

    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("Name") { row in name(row) }.width(min: 90, ideal: 230)
            TableColumn("Size") { r in Text(Fmt.bytes(r.size)).monospacedDigit() }.width(80)
            if !compact {
                TableColumn("Created") { r in Text(Fmt.ago(r.created)).foregroundStyle(.secondary) }.width(100)
                TableColumn("In use") { r in
                    if r.usedBy > 0 { Label("\(r.usedBy)", systemImage: "shippingbox").labelStyle(.titleAndIcon) } else {
                        Text("No").foregroundStyle(.secondary)
                    }
                }.width(64)
                TableColumn("ID") { r in
                    Text(r.image?.shortID ?? "").font(.body.monospaced()).unhyphenated().foregroundStyle(.secondary).padding(.trailing, Space.s)
                }.width(120)
            }
        }
        .motion(Motion.standard, value: rows.map(\.id))
        .onKeyPress(.rightArrow) { expandSelected(true) }
        .onKeyPress(.leftArrow) { expandSelected(false) }
        .resourceRows(selection: $selection, narrow: $narrow, confirm: confirm) { ids in
            let image = ids.count == 1 ? ids.first.flatMap { ImageGrouping.image(for: $0, in: rows) } : nil
            Button("Copy ID", systemImage: "doc.on.doc") { copyToPasteboard(image?.id ?? "") }.disabled(image == nil)
            Toggle("Group by Repository", isOn: $grouped)
            Divider()
        }
    }

    @ViewBuilder private func name(_ row: ImageRow) -> some View {
        if row.isGroup {
            let open = rows.contains { $0.nested && row.tags.first?.id == $0.id }
            Button { toggle([row.id], nil) } label: {
                HStack(spacing: Space.s) {
                    ImageGlyph(reference: row.title, size: Self.glyph)
                    Text(row.title).fontWeight(.medium).lineLimit(1)
                    Text(Fmt.count(row.tags.count, "tag")).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide tags" : "Show tags")
            .accessibilityLabel("\(row.title), \(row.tags.count) tags")
            .accessibilityValue(open ? "Expanded" : "Collapsed")
        } else {
            HStack(spacing: Space.s) {
                ImageGlyph(reference: row.title, size: Self.glyph)
                // A tag under its repository shows only the tag; an untagged image shows its short ID.
                Text(row.nested ? String(row.title.dropFirst(ImageGrouping.repository(row.title).count + 1)) : row.title)
                    .font(row.image.map(ImageGrouping.references)?.isEmpty ?? false ? Font.body.monospaced() : Font.body)
                    .lineLimit(1).help(row.title)
            }
            .padding(.leading, row.nested ? Space.panel : 0)
            .accessibilityLabel(row.title)
        }
    }

    private func expandSelected(_ open: Bool) -> KeyPress.Result {
        let groups = selection.filter { $0.hasPrefix(ImageGrouping.groupPrefix) }
        guard !groups.isEmpty else { return .ignored }
        toggle(Array(groups), open)
        return .handled
    }
}
