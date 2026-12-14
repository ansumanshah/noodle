import AppKit

/// The reasoning of the reply in progress.
struct ModelLiveReasoning: Equatable {
    var text = ""
    var thinking = false
    var seconds: Double?

    /// Open while the model thinks and closed once it answers; a click flips whichever of the two applies.
    func isOpen(_ toggled: Set<String>) -> Bool {
        thinking != toggled.contains(ModelReasoningText.liveKey(thinking: thinking))
    }
}

/// The reasoning block in the transcript: one clickable line, the text under it when open.
@MainActor
enum ModelReasoningText {
    static func key(_ id: UUID) -> String { "think:" + id.uuidString }
    nonisolated static func liveKey(thinking: Bool) -> String { thinking ? "think:live" : "think:live-done" }

    static func saved(_ parsed: ModelReasoning, message: ModelChatMessage, expanded: Set<String>) -> NSAttributedString {
        block(ModelReasoning.title(thinking: false, seconds: message.thinkingSeconds), text: parsed.reasoning,
              key: key(message.id), open: expanded.contains(key(message.id)))
    }

    static func live(_ state: ModelLiveReasoning, expanded: Set<String>) -> NSAttributedString {
        block(ModelReasoning.title(thinking: state.thinking, seconds: state.seconds), text: state.text,
              key: liveKey(thinking: state.thinking), open: state.isOpen(expanded))
    }

    private static func block(_ title: String, text: String, key: String, open: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        guard !text.isEmpty else { return result }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 6
        let size = NSFont.smallSystemFontSize
        result.append(NSAttributedString(string: title + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style, .modelToolAction: key, .cursor: NSCursor.pointingHand,
        ]))
        if open {
            result.append(NSAttributedString(string: text + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
        }
        return result
    }
}

extension ModelChatScrollView {
    /// shortcut: a text view cannot spring its line heights, so the change crossfades; spring it if the block becomes a view.
    func crossfade() {
        transcript.wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.12 : 0.25
        transcript.layer?.add(fade, forKey: "reasoning")
    }
}
