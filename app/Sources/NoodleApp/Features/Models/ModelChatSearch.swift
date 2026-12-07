import Foundation

/// Sidebar chat search: title and message text, ignoring case and diacritics.
enum ModelChatSearch {
    static func filter(_ conversations: [ModelConversation], query: String) -> [ModelConversation] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return conversations }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return conversations.filter { conversation in
            conversation.title.range(of: needle, options: options) != nil
                || conversation.messages.contains { $0.content.range(of: needle, options: options) != nil }
        }
    }
}
