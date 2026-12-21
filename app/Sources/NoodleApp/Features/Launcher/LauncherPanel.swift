import AppKit

/// A panel that takes typing without activating Noodle, so the app in front stays in front.
final class LauncherPanel: NSPanel {
    var onDismiss: () -> Void = {}
    var onOpenInChat: () -> Void = {}
    var onNew: () -> Void = {}

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        setAccessibilityLabel(String(localized: "Noodle launcher"))
    }

    override var canBecomeKey: Bool { true }

    /// A click elsewhere or another app coming forward hides the panel, like Esc.
    override func resignKey() {
        super.resignKey()
        onDismiss()
    }

    override func sendEvent(_ event: NSEvent) {
        // Esc first ends an input method's composition.
        if event.type == .keyDown, event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            onDismiss()
        } else {
            super.sendEvent(event)
        }
    }

    /// No menu bar of ours is active over another app, so editing shortcuts are sent by hand.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        if event.keyCode == 36 { onOpenInChat(); return true }
        let action: Selector? = switch event.charactersIgnoringModifiers {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": Selector(("undo:"))
        default: nil
        }
        if event.charactersIgnoringModifiers == "n" { onNew(); return true }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}
