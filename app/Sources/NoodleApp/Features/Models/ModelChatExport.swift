import Foundation

/// A chat as a Markdown file: the title, then each message under its role. Message text is already Markdown, so code blocks stay as written.
enum ModelChatExport {
    static func markdown(_ conversation: ModelConversation) -> String {
        var out = "# \(conversation.title)\n"
        for message in conversation.messages {
            out += "\n## \(message.role == .user ? "You" : "Assistant")\n\n"
            let files = (message.attachments ?? []) + (message.documents ?? []).map(\.name)
            if !files.isEmpty { out += "_Attached: \(files.joined(separator: ", "))_\n\n" }
            out += (message.role == .assistant ? ModelReasoning(message.content).answer : message.content) + "\n"
        }
        return out
    }

    /// A file name safe on disk: no slashes or colons, never empty.
    static func fileName(_ conversation: ModelConversation) -> String {
        let name = conversation.title.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "Chat" : name) + ".md"
    }
}
