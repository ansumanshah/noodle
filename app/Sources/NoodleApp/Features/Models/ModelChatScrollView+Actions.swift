import AppKit
import Foundation
import NoodleCore

/// Hover toolbar, VoiceOver actions and message actions for the transcript.
extension ModelChatScrollView {
    /// VoiceOver reaches the same actions on the latest message, since messages are not separate elements.
    func updateAccessibilityActions() {
        let toolActions = allTools.suffix(10).flatMap { call in
            [NSAccessibilityCustomAction(name: String(localized: "Details: \(call.summary)")) { [weak self] in
                self?.runTool("toggle:\(call.id)") ?? false
            }] + (tools.undoable.contains(call.id) && call.state == .done ? [
                NSAccessibilityCustomAction(name: String(localized: "Undo: \(call.summary)")) { [weak self] in
                    self?.runTool("undo:\(call.id)") ?? false
                }] : [])
        }
        let thoughts = messages.suffix(2).filter { !ModelReasoning($0.content).reasoning.isEmpty }.map { message in
            NSAccessibilityCustomAction(name: String(localized: "Show or hide reasoning")) { [weak self] in
                self?.runTool(ModelReasoningText.key(message.id)) ?? false
            }
        }
        guard !receiving, let last = messages.last else { transcript.setAccessibilityCustomActions(toolActions + thoughts); return }
        let name = last.role == .user ? String(localized: "message") : String(localized: "reply")
        transcript.setAccessibilityCustomActions(
            ModelMessageAction.available(role: last.role, isLast: true).map { action in
                NSAccessibilityCustomAction(name: "\(action.title) \(name)") { [weak self] in
                    self?.run(action, on: last); return true
                }
            } + toolActions + thoughts)
    }

    func updateActions() {
        guard let id = hoveredID, !receiving, let position = messages.firstIndex(where: { $0.id == id }),
              messageRanges.indices.contains(position), let container = transcript.textContainer,
              let manager = transcript.layoutManager else {
            actions.visible = false
            return
        }
        let message = messages[position]
        actions.role = message.role
        actions.canRegenerate = position == messages.count - 1
        let glyphs = manager.glyphRange(forCharacterRange: messageRanges[position], actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let size = actionsView.fittingSize
        let origin = transcript.textContainerOrigin
        let left = origin.x, right = origin.x + container.containerSize.width - ModelsChrome.bubblePaddingH
        actionsView.frame = NSRect(x: message.role == .user ? right - size.width : left,
                                   y: origin.y + rect.maxY - size.height - 2, width: size.width, height: size.height)
        actionsView.isHidden = false
        actions.visible = true
    }

    func perform(_ action: ModelMessageAction) {
        guard let message = messages.first(where: { $0.id == hoveredID }) else { return }
        run(action, on: message)
    }

    func run(_ action: ModelMessageAction, on message: ModelChatMessage) {
        if action == .copy {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.role == .assistant ? ModelReasoning(message.content).answer : message.content, forType: .string)
            actions.copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.actions.copied = false }
        } else {
            actions.visible = false
            hoveredID = nil
            onAction(action, message)
        }
    }
}
