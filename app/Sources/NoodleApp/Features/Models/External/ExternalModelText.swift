import Foundation
import NoodleModels
import SwiftUI

/// Words for a model another app downloaded; Noodle reads it where it is and never changes it.
enum ExternalModelText {
    static func format(_ model: LocalModel) -> String? {
        model.unsupported == nil ? (model.backend == .mlx ? "MLX" : "GGUF") : nil
    }

    static func subtitle(_ model: LocalModel, running: Bool) -> String? {
        guard let source = model.source else { return nil }
        return [running ? String(localized: "Running") : nil, String(localized: "From \(source)"), format(model)].compactMap { $0 }.joined(separator: " · ")
    }

    static func location(_ model: LocalModel) -> String? {
        model.location.map { ($0 as NSString).abbreviatingWithTildeInPath }
    }
}

struct ExternalModelNote: View {
    let model: LocalModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(model.unsupported ?? String(localized: "Downloaded by another app. Noodle reads it where it is and never changes it."))
                .fixedSize(horizontal: false, vertical: true)
            if let location = ExternalModelText.location(model) {
                Text(location).font(.caption.monospaced()).unhyphenated().textSelection(.enabled)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}
