import SwiftUI

/// One quiet line under the composer: model, speed, context used and cache reuse.
struct ModelChatStatsFooter: View {
    let metrics: ModelGenerationMetrics?
    let modelName: String?
    let streaming: Bool
    let contextLimit: Int?

    var body: some View {
        let line = metrics?.statsLine(model: modelName, streaming: streaming, contextLimit: contextLimit) ?? modelName ?? ""
        if !line.isEmpty {
            Text(line).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.xs)
                .accessibilityLabel("Chat stats: \(line)")
        }
    }
}
