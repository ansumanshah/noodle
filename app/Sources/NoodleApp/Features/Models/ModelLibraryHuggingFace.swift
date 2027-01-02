import NoodleModels
import SwiftUI

/// Turns Library search text into a Hugging Face GGUF reference, validated by the CLI's own rules.
enum ModelLibraryHuggingFace {
    static func reference(_ query: String, catalog: [LocalModel]) -> LocalModelHuggingFace.Reference? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.lowercased().hasPrefix("hf.co/") { return try? .init("hf.co/" + text.dropFirst(6)) }
        if let url = URL(string: text), let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()) {
            guard let host = url.host?.lowercased(), host == "huggingface.co" || host == "www.huggingface.co" else { return nil }
            // Only org/repo matter: /tree/main, /blob/... and the like are dropped.
            let parts = url.pathComponents.filter { $0 != "/" }
            return parts.count >= 2 ? try? .init("hf.co/\(parts[0])/\(parts[1])") : nil
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, ModelLibraryPolicy.models(catalog, query: text, filter: .all).isEmpty else { return nil }
        return try? .init("hf.co/" + text)
    }

    /// The CLI reports a gated or private repo as an authorisation failure.
    static func isGated(_ problem: ModelsPageStore.Problem?, id: String) -> Bool {
        guard let problem, problem.retry == .download(id) else { return false }
        let detail = problem.detail.lowercased()
        return ["gated", "401", "403", "token", "authoriz"].contains { detail.contains($0) }
    }
}

struct ModelLibraryHuggingFaceRow: View {
    let reference: LocalModelHuggingFace.Reference
    let busy: Bool
    let gated: Bool
    let download: () -> Void
    @Environment(\.openSettings) private var openSettings

    private var name: String {
        "\(reference.organization)/\(reference.repository)" + (reference.quantization.map { " (\($0))" } ?? "")
    }

    /// The model's page, which states its license. The author picks it, so Noodle does not vouch for it.
    private var page: URL? { URL(string: "https://huggingface.co/\(reference.organization)/\(reference.repository)") }

    var body: some View {
        HStack(spacing: ModelLibraryColumns.spacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Download \(name) from Hugging Face").font(.callout.weight(.medium)).lineLimit(2)
                HStack(spacing: Space.xs) {
                    Text("Only GGUF repositories are supported.")
                    if let page { Link("Check the license", destination: page).buttonStyle(.textLink) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if gated {
                    HStack(spacing: 4) {
                        Text("This repository needs access. Add your Hugging Face token in")
                        Button("Settings") { openSettings() }.buttonStyle(.textLink)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Download", systemImage: "arrow.down", action: download)
                .buttonStyle(ControlButtonStyle(tint: .primary, fill: true)).disabled(busy)
        }
        .padding(.horizontal, Space.panel).padding(.vertical, Space.m)
        .cardSurface(padding: 0, tinted: false)
    }
}
