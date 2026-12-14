import CoreGraphics
import Foundation

/// The pure parts of the helper: request lines, key names and tree lines. No AX or CGEvent here, so tests run on any Mac.
enum ComputerText {
    /// Guest listener port, outside the 1030-1035 block the Linux guests use (docs/architecture/protocol.md).
    static let port: UInt32 = 1040
    /// A request line longer than this is refused; typed text is the only big field.
    static let maximumRequestBytes = 1 << 20

    // MARK: - Tree lines

    /// One line per element: `[ref] role "title" = "value" x,y wxh`. Roles drop the AX prefix and are lowercased.
    static func line(ref: Int, depth: Int, role: String, title: String?, value: String?, frame: CGRect?) -> String {
        var line = String(repeating: "  ", count: depth) + "[\(ref)] " + shortRole(role)
        if let title = clean(title) { line += " \"\(title)\"" }
        if let value = clean(value), value != clean(title) { line += " = \"\(value)\"" }
        if let frame, frame.width > 0, frame.height > 0 {
            line += " \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
        }
        return line
    }

    static func shortRole(_ role: String) -> String {
        let bare = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return bare.lowercased()
    }

    /// Unnamed containers get no line and no ref; their children move up a level. Everything named or actionable stays.
    static func isPlainContainer(role: String, title: String?, value: String?) -> Bool {
        guard clean(title) == nil, clean(value) == nil else { return false }
        return ["AXGroup", "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXLayoutItem", "AXUnknown", "AXSplitter", "AXList", "AXOutline", "AXBrowser"]
            .contains(role)
    }

    /// One line, at most 120 characters, quotes kept readable.
    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        return flat.count > 120 ? String(flat.prefix(119)) + "…" : flat
    }

    // MARK: - Keys

    struct Key: Equatable {
        let code: CGKeyCode
        let flags: CGEventFlags
    }

    /// `cmd+shift+t`, `return`, `f5`, `space`. Modifiers: cmd, shift, option (alt), control (ctrl), fn.
    static func key(_ spec: String) -> Key? {
        let parts = spec.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name = parts.last, !name.isEmpty else { return nil }
        var flags: CGEventFlags = []
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "option", "opt", "alt": flags.insert(.maskAlternate)
            case "control", "ctrl": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: return nil
            }
        }
        guard let code = keyCodes[name] else { return nil }
        return Key(code: code, flags: flags)
    }

    /// ANSI layout virtual key codes (HIToolbox Events.h).
    static let keyCodes: [String: CGKeyCode] = {
        var codes: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "-": 27, "=": 24, "[": 33, "]": 30, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44, "\\": 42, "`": 50,
        ]
        let letters: [(String, CGKeyCode)] = [
            ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9), ("b", 11), ("q", 12),
            ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32), ("i", 34), ("p", 35), ("l", 37), ("j", 38),
            ("k", 40), ("n", 45), ("m", 46),
            ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("9", 25), ("7", 26), ("8", 28), ("0", 29),
        ]
        for (name, code) in letters { codes[name] = code }
        let functionKeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, code) in functionKeys.enumerated() { codes["f\(index + 1)"] = code }
        return codes
    }()

    // MARK: - Requests

    struct Request {
        enum Target: Equatable {
            case ref(Int)
            case point(CGPoint)
        }

        let op: String
        let fields: [String: Any]

        init(line: Data) throws {
            guard line.count <= ComputerText.maximumRequestBytes else { throw ComputerError("The request is over 1 MB.") }
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let op = object["op"] as? String else {
                throw ComputerError("Send one JSON object per line with an \"op\".")
            }
            self.op = op
            fields = object
        }

        func string(_ key: String) -> String? { fields[key] as? String }
        func number(_ key: String) -> Double? { (fields[key] as? NSNumber)?.doubleValue }

        /// A ref from the last tree, or x and y in screen points (the screenshot's pixels at 1x).
        func target() throws -> Target {
            if let ref = number("ref") { return .ref(Int(ref)) }
            if let ref = string("ref").flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) }) { return .ref(ref) }
            if let x = number("x"), let y = number("y") { return .point(CGPoint(x: x, y: y)) }
            throw ComputerError("Give a ref from machine_tree, or x and y.")
        }
    }
}

struct ComputerError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
