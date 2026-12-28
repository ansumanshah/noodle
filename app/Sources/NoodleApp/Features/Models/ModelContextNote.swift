import Foundation
import NoodleModels

/// What the chat says while its model runs with a smaller context than usual.
enum ModelContextNote {
    static func text(_ status: LocalModelStatus) -> String? {
        guard status.phase == .ready, let tokens = status.contextTokens, let full = status.fullContextTokens, tokens < full else { return nil }
        return String(localized: "Memory was short, so this model remembers less of a chat: \(tokens.formatted()) tokens instead of \(full.formatted()).")
    }
}
