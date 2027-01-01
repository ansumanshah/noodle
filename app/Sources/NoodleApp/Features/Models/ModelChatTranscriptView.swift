import AppKit
import NoodleCore
import SwiftUI

/// One native document permits selection across messages and avoids nested scroll panes.
struct ModelChatTranscriptView: NSViewRepresentable {
    let conversationID: UUID?
    let messages: [ModelChatMessage]
    let liveText: String
    let fallbackText: String
    let receiving: Bool
    var tools = ModelToolState()
    var reasoning = ModelLiveReasoning()
    var onThink: (String) -> Void = { _ in }
    var onAction: (ModelMessageAction, ModelChatMessage) -> Void = { _, _ in }
    var onTool: (ModelToolAction, ModelToolCall) -> Void = { _, _ in }

    func makeNSView(context: Context) -> ModelChatScrollView { ModelChatScrollView() }

    func updateNSView(_ view: ModelChatScrollView, context: Context) {
        view.onAction = onAction
        view.onTool = onTool
        view.onThink = onThink
        view.apply(conversationID: conversationID, messages: messages, liveText: liveText,
                   fallbackText: fallbackText, receiving: receiving, tools: tools, reasoning: reasoning)
    }
}

enum ModelToolAction { case toggle, undo }

/// What the transcript needs to draw tool cards: the reply in progress, which cards are open, which writes can be undone.
struct ModelToolState: Equatable {
    var live: [ModelToolCall] = []
    var expanded: Set<String> = []
    var undoable: Set<String> = []
}

@MainActor
final class ModelChatScrollView: NSScrollView {
    let transcript: NSTextView = {
        // TextKit 1 with a layout manager that draws the bubbles and code panels.
        let storage = NSTextStorage()
        let manager = ModelChatLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        manager.addTextContainer(container)
        return ModelChatTextView(frame: .zero, textContainer: container)
    }()
    private var conversationID: UUID?
    private var messageIDs: [UUID] = []
    private var messageContents: [String] = []
    private var liveText = ""
    /// UTF-16 length and last 32 units of the appended live text, so a token append checks only the boundary.
    private var liveLength = 0, liveTail = ""
    private var fallbackText = ""
    private func extendsLive(_ text: NSString) -> Bool {
        let n = (liveTail as NSString).length
        return text.length >= liveLength && text.substring(with: NSRange(location: liveLength - n, length: n)) == liveTail
    }
    var receiving = false
    private var initialized = false
    private var sizing = false
    var cachedMessages: [UUID: (content: String, rendered: NSAttributedString)] = [:]
    let bodyFont = NSFont.systemFont(ofSize: 14)
    private var builtForWidth: CGFloat = 0
    var messages: [ModelChatMessage] = []
    var onAction: (ModelMessageAction, ModelChatMessage) -> Void = { _, _ in }
    var onTool: (ModelToolAction, ModelToolCall) -> Void = { _, _ in }
    var tools = ModelToolState()
    var onThink: (String) -> Void = { _ in }
    var liveReasoning = ModelLiveReasoning()
    private var savedTools: [[ModelToolCall]] = []
    private let spinner: NSProgressIndicator = {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        return spinner
    }()
    /// Each message's character range, including the gap after it, so the pointer in the gap keeps its toolbar.
    var messageRanges: [NSRange] = []
    var hoveredID: UUID?
    let actions = ModelMessageActionsState()
    lazy var actionsView = NSHostingView(rootView: ModelMessageActionsBar(state: actions))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasVerticalScroller = false
        autohidesScrollers = true
        drawsBackground = false
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.isRichText = true
        transcript.drawsBackground = false
        transcript.textContainerInset = NSSize(width: ModelsChrome.gutter, height: 28)
        transcript.isHorizontallyResizable = false
        transcript.isVerticallyResizable = true
        transcript.minSize = .zero
        transcript.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        transcript.autoresizingMask = [.width]
        transcript.textContainer?.widthTracksTextView = true
        transcript.textContainer?.lineBreakMode = .byWordWrapping
        transcript.textContainer?.lineFragmentPadding = 0
        transcript.setAccessibilityLabel(String(localized: "Model conversation"))
        transcript.setAccessibilityIdentifier("model-chat-transcript")
        documentView = transcript
        actions.perform = { [weak self] action in self?.perform(action) }
        actionsView.isHidden = true
        transcript.addSubview(actionsView)
        (transcript as? ModelChatTextView)?.hover = { [weak self] point in self?.hover(at: point) }
        (transcript as? ModelChatTextView)?.contextMenu = { [weak self] point in self?.menu(at: point) }
        (transcript as? ModelChatTextView)?.click = { [weak self] point in self?.clickTool(at: point) ?? false }
        transcript.addSubview(spinner)
    }

    private func messageIndex(at point: NSPoint, in manager: NSLayoutManager, container: NSTextContainer) -> Int? {
        guard (transcript.textStorage?.length ?? 0) > 0 else { return nil }
        let local = NSPoint(x: point.x - transcript.textContainerOrigin.x, y: point.y - transcript.textContainerOrigin.y)
        let index = manager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        return messageRanges.firstIndex(where: { NSLocationInRange(index, $0) }).flatMap { messages.indices.contains($0) ? $0 : nil }
    }

    private func menu(at point: NSPoint) -> NSMenu? {
        guard !receiving, let container = transcript.textContainer, let manager = transcript.layoutManager,
              let index = messageIndex(at: point, in: manager, container: container) else { return nil }
        let message = messages[index]
        let menu = NSMenu()
        for action in ModelMessageAction.available(role: message.role, isLast: index == messages.count - 1) {
            let item = NSMenuItem(title: action.title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuChoice(action: action, message: message)
            menu.addItem(item)
        }
        return menu
    }

    private final class MenuChoice: NSObject {
        let action: ModelMessageAction, message: ModelChatMessage
        init(action: ModelMessageAction, message: ModelChatMessage) { self.action = action; self.message = message }
    }

    @objc private func runMenuAction(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? MenuChoice else { return }
        run(choice.action, on: choice.message)
    }

    private func hover(at point: NSPoint?) {
        var id: UUID?
        if let point, !receiving, let container = transcript.textContainer, let manager = transcript.layoutManager {
            id = messageIndex(at: point, in: manager, container: container).map { messages[$0].id }
        }
        guard id != hoveredID else { return }
        hoveredID = id
        updateActions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() { super.layout(); sizeDocument() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); sizeDocument() }

    func apply(conversationID: UUID?, messages: [ModelChatMessage], liveText: String,
               fallbackText: String, receiving: Bool, tools: ModelToolState = .init(), reasoning: ModelLiveReasoning = .init()) {
        let changedConversation = initialized && self.conversationID != conversationID
        let ids = messages.map(\.id)
        let contents = messages.map(\.content)
        let saved = messages.map { $0.tools ?? [] }
        let historyChanged = messageIDs != ids || messageContents != contents || savedTools != saved || self.tools != tools
            || liveReasoning != reasoning
        // A block opening or closing changes the height at once; a crossfade carries it.
        let folds = initialized && !changedConversation
            && (self.tools.expanded != tools.expanded || liveReasoning.isOpen(tools.expanded) != reasoning.isOpen(self.tools.expanded))
        let width = containerWidth
        let changed = !initialized || changedConversation || historyChanged || self.liveText != liveText
            || self.fallbackText != fallbackText || self.receiving != receiving || abs(builtForWidth - width) > 0.5
        guard changed, let storage = transcript.textStorage else { return }
        let origin = contentView.bounds.origin
        let selection = transcript.selectedRanges
        let distance = ModelResponseScrollPolicy.distanceFromBottom(
            contentHeight: transcript.bounds.height, offsetY: origin.y, viewportHeight: contentView.bounds.height)
        let follows = !initialized || changedConversation || ModelResponseScrollPolicy.followsAppend(
            distanceFromBottom: distance, hasSelection: selection.contains { $0.rangeValue.length > 0 })

        // During a response, mutate only the new suffix. Completed Markdown is cached.
        if initialized, !changedConversation, !historyChanged, self.receiving, receiving, abs(builtForWidth - width) <= 0.5,
           self.fallbackText == fallbackText, extendsLive(liveText as NSString) {
            let suffix = (liveText as NSString).substring(from: liveLength)
            storage.append(NSAttributedString(string: suffix, attributes: bodyAttributes))
        } else {
            let document = NSMutableAttributedString(string: "")
            var ranges: [NSRange] = []
            for message in messages {
                let start = document.length
                defer { ranges.append(NSRange(location: start, length: document.length - start)) }
                appendMessage(message, to: document, width: width, tools: tools)
            }
            messageRanges = ranges
            if receiving {
                document.append(heading("Noodle"))
                document.append(ModelReasoningText.live(reasoning, expanded: tools.expanded))
                document.append(ModelToolCardText.cards(tools.live, expanded: tools.expanded, undoable: tools.undoable))
                document.append(NSAttributedString(string: liveText, attributes: bodyAttributes))
            } else if messages.isEmpty, !fallbackText.isEmpty {
                document.append(heading("Noodle"))
                document.append(ModelChatMarkdown.render(fallbackText, font: bodyFont))
            }
            if folds { crossfade() }
            storage.setAttributedString(document)
            let retained = Set(ids)
            cachedMessages = cachedMessages.filter { retained.contains($0.key) }
        }
        self.conversationID = conversationID
        self.messageIDs = ids
        self.messageContents = contents
        self.savedTools = saved
        self.tools = tools
        liveReasoning = reasoning
        self.liveText = liveText
        let live = liveText as NSString
        liveLength = live.length; liveTail = live.substring(from: max(0, live.length - 32))
        self.fallbackText = fallbackText
        self.receiving = receiving
        self.messages = messages
        builtForWidth = width
        initialized = true
        sizeDocument()
        if changedConversation {
            transcript.setSelectedRange(NSRange(location: 0, length: 0))
        } else {
            let length = storage.length
            transcript.selectedRanges = selection.map {
                let range = $0.rangeValue
                let start = min(range.location, length)
                return NSValue(range: NSRange(location: start, length: min(range.length, length - start)))
            }
        }
        updateActions()
        updateAccessibilityActions()
        placeSpinner()
        position(at: follows ? NSPoint(x: 0, y: transcript.frame.height - contentView.bounds.height) : origin)
    }

    /// Width the text container lays out in: the reading measure, or the view when narrower.
    private var containerWidth: CGFloat {
        max(1, contentView.bounds.width - Self.inset(for: contentView.bounds.width) * 2)
    }

    private static func inset(for width: CGFloat) -> CGFloat {
        max(ModelsChrome.gutter, ((width - ModelsChrome.readingWidth) / 2).rounded())
    }

    /// The reading measure moved: re-lay the bubbles, which depend on the container width.
    private func rebuildForWidth() {
        guard initialized, abs(builtForWidth - containerWidth) > 0.5 else { return }
        apply(conversationID: conversationID, messages: messages, liveText: liveText,
              fallbackText: fallbackText, receiving: receiving, tools: tools, reasoning: liveReasoning)
        // Bubbles are drawn by the view from glyph bounds. A partial redraw after a width change left the old
        // bubble edge behind for a frame while a reply streamed, so repaint the whole transcript.
        transcript.needsDisplay = true
    }

    private func sizeDocument() {
        guard !sizing, let container = transcript.textContainer, let manager = transcript.layoutManager else { return }
        sizing = true
        defer { sizing = false }
        let origin = contentView.bounds.origin
        let width = max(1, contentView.bounds.width)
        let inset = Self.inset(for: width)
        if transcript.textContainerInset.width != inset {
            transcript.textContainerInset = NSSize(width: inset, height: transcript.textContainerInset.height)
        }
        if transcript.frame.origin != .zero { transcript.setFrameOrigin(.zero) }
        transcript.setFrameSize(NSSize(width: width, height: transcript.frame.height))
        container.containerSize = NSSize(width: max(1, width - transcript.textContainerInset.width * 2),
                                         height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let contentHeight = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
        transcript.setFrameSize(NSSize(width: width, height: max(contentView.bounds.height, contentHeight + 48)))
        position(at: origin)
        if initialized, abs(builtForWidth - containerWidth) > 0.5 {
            Task { @MainActor [weak self] in self?.rebuildForWidth() }
        }
    }

    private func position(at point: NSPoint) {
        let maximum = max(0, transcript.frame.height - contentView.bounds.height)
        contentView.scroll(to: NSPoint(x: 0, y: min(maximum, max(0, point.y))))
        reflectScrolledClipView(contentView)
    }
}

// MARK: - Tool cards

extension ModelChatScrollView {
    var allTools: [ModelToolCall] { messages.flatMap { $0.tools ?? [] } + tools.live }

    /// Opens or closes the card under the point, or undoes its write.
    private func clickTool(at point: NSPoint) -> Bool {
        guard let manager = transcript.layoutManager, let container = transcript.textContainer,
              let storage = transcript.textStorage, storage.length > 0 else { return false }
        let local = NSPoint(x: point.x - transcript.textContainerOrigin.x, y: point.y - transcript.textContainerOrigin.y)
        let glyph = manager.glyphIndex(for: local, in: container)
        guard manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local) else { return false }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard index < storage.length, let value = storage.attribute(.modelToolAction, at: index, effectiveRange: nil) as? String else { return false }
        return runTool(value)
    }

    @discardableResult
    func runTool(_ value: String) -> Bool {
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[0] == "think" { onThink(value); return true }
        guard parts.count == 2, let call = allTools.first(where: { $0.id == parts[1] }) else { return false }
        onTool(parts[0] == "undo" ? .undo : .toggle, call)
        return true
    }

    /// The spinner sits on the running card's icon; Reduce Motion keeps it still.
    private func placeSpinner() {
        guard let storage = transcript.textStorage, let manager = transcript.layoutManager, let container = transcript.textContainer else { return }
        var found: NSRange?
        storage.enumerateAttribute(.modelToolRunning, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value != nil { found = range; stop.pointee = true }
        }
        guard let found else { spinner.stopAnimation(nil); spinner.isHidden = true; return }
        let glyphs = manager.glyphRange(forCharacterRange: found, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = transcript.textContainerOrigin
        spinner.frame = NSRect(x: origin.x + rect.minX - 1, y: origin.y + rect.midY - 8, width: 16, height: 16)
        spinner.isHidden = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { spinner.stopAnimation(nil); spinner.isDisplayedWhenStopped = true } else {
            spinner.startAnimation(nil)
        }
    }
}
