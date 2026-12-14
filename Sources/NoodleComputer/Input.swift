import CoreGraphics
import Foundation

/// Synthetic input posted to the guest's own window server. The host's mouse and keyboard are never involved.
enum Input {
    nonisolated(unsafe) private static let source = CGEventSource(stateID: .hidSystemState)

    static func click(at point: CGPoint, right: Bool, count: Int) {
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) =
            right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
        for click in 1...count {
            for type in [down, up] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    /// Unicode text, independent of the keyboard layout. Newlines press Return.
    static func type(_ text: String) {
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0, let enter = ComputerText.key("return") { press(enter) }
            var units = Array(line.utf16)[...]
            while !units.isEmpty {
                // CGEvent takes at most 20 UTF-16 units per event.
                let chunk = Array(units.prefix(20))
                units = units.dropFirst(chunk.count)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    chunk.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                    event?.post(tap: .cghidEventTap)
                }
            }
        }
    }

    static func press(_ key: ComputerText.Key) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: down)
            event?.flags = key.flags
            event?.post(tap: .cghidEventTap)
        }
    }

    static func scroll(at point: CGPoint, dx: Int32, dy: Int32) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        // Positive dy scrolls the content down, like a person dragging the scroll bar down.
        CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: -dy, wheel2: -dx, wheel3: 0)?.post(tap: .cghidEventTap)
    }
}
