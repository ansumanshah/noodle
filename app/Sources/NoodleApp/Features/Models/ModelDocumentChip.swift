import SwiftUI

/// A document in the composer or on a sent message: icon, name, size or page count, and a remove button when editable.
struct ModelDocumentChip: View {
    let document: ModelChatDocument
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: document.source != nil ? "globe" : document.pages == nil ? "doc.text" : "doc.richtext").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(document.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(document.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: 180, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            if let remove {
                Button("Remove \(document.name)", systemImage: "xmark.circle.fill", action: remove)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Remove document")
            }
        }
        .padding(.horizontal, 10).frame(height: Control.height)
        .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .focusable(remove != nil)
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            guard let remove else { return .ignored }
            remove(); return .handled
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Attached document \(document.name), \(document.detail)")
    }
}

/// Everything in the composer, so an edit can put it back afterwards.
struct ModelComposerDraft {
    var text = ""
    var images: [ModelDraftImage] = []
    var video: ModelDraftVideo?
    var audio: ModelDraftAudio?
    var documents: [ModelDraftDocument] = []
}
