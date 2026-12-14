import AppKit
import ApplicationServices
import CoreGraphics

/// The guest's own desktop: accessibility tree, input events and screenshots. Runs in the logged-in user's session.
/// One request at a time (the server holds a lock), so the ref table needs no other guard.
final class Desktop: @unchecked Sendable {
    /// Refs from the last `tree`, valid until the next one.
    private var refs: [AXUIElement] = []

    func handle(_ request: ComputerText.Request) throws -> [String: Any] {
        switch request.op {
        case "hello":
            return ["text": "noodle-computer \(helperVersion), macOS \(ProcessInfo.processInfo.operatingSystemVersionString). " +
                "Accessibility: \(AXIsProcessTrusted() ? "on" : "off"). Screen recording: \(CGPreflightScreenCaptureAccess() ? "on" : "off")."]
        case "tree": return ["text": try tree(app: request.string("app"), limit: Int(request.number("limit") ?? 400))]
        case "screenshot": return try Screenshot.capture()
        case "click":
            try requireAccessibility()
            return ["text": try click(request.target(), button: request.string("button") ?? "left", count: Int(request.number("count") ?? 1))]
        case "type":
            try requireAccessibility()
            guard let text = request.string("text"), !text.isEmpty else { throw ComputerError("Give the text to type.") }
            Input.type(text)
            return ["text": "Typed \(text.count) characters."]
        case "key":
            try requireAccessibility()
            guard let spec = request.string("key"), let key = ComputerText.key(spec) else {
                throw ComputerError("Unknown key. Use names like return, escape, tab, left, f5, cmd+n, cmd+shift+t.")
            }
            let times = max(1, min(Int(request.number("repeat") ?? 1), 50))
            for _ in 0..<times { Input.press(key) }
            return ["text": "Pressed \(spec)" + (times > 1 ? " \(times) times." : ".")]
        case "scroll":
            try requireAccessibility()
            let point = try point(for: request.target())
            let dy = Int32(request.number("dy") ?? 0), dx = Int32(request.number("dx") ?? 0)
            Input.scroll(at: point, dx: dx, dy: dy)
            return ["text": "Scrolled \(dy) lines down, \(dx) right at \(Int(point.x)),\(Int(point.y))."]
        default: throw ComputerError("Unknown op \(request.op).")
        }
    }

    private func requireAccessibility() throws {
        guard AXIsProcessTrusted() else {
            throw ComputerError("Accessibility is off for noodle-computer inside the machine. Grant it once in the base machine: " +
                "System Settings > Privacy & Security > Accessibility.")
        }
    }

    // MARK: - Tree

    private func tree(app name: String?, limit: Int) throws -> String {
        try requireAccessibility()
        let running = NSWorkspace.shared.runningApplications
        let app: NSRunningApplication? = if let name {
            running.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame || $0.bundleIdentifier == name }
        } else {
            NSWorkspace.shared.frontmostApplication
        }
        guard let app else {
            let names = running.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName).sorted()
            throw ComputerError("No running app called \(name ?? "?"). Running: \(names.joined(separator: ", ")).")
        }
        refs = []
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var lines = ["app \(app.localizedName ?? "?") (pid \(app.processIdentifier))"]
        let windows = AX.children(root, "AXWindows")
        let roots = app.bundleIdentifier == "com.apple.dock" ? AX.children(root, "AXChildren") : windows
        var budget = max(20, min(limit, 2000))
        for window in roots { walk(window, depth: 0, into: &lines, budget: &budget) }
        if windows.isEmpty, app.bundleIdentifier != "com.apple.dock" { lines.append("(no windows)") }
        // Menu bar: top level only; open a menu by clicking it, then ask for the tree again.
        if let bar = AX.element(root, "AXMenuBar") {
            let menus = AX.children(bar, "AXChildren").compactMap { item -> String? in
                refs.append(item)
                return AX.string(item, "AXTitle").map { "[\(refs.count)] \($0)" }
            }
            lines.append("menu bar: " + menus.joined(separator: "  "))
        }
        if budget <= 0 { lines.append("[Cut at \(limit) elements; ask for one app or close windows.]") }
        return lines.joined(separator: "\n")
    }

    private func walk(_ element: AXUIElement, depth: Int, into lines: inout [String], budget: inout Int) {
        guard budget > 0, depth < 40 else { return }
        let role = AX.string(element, "AXRole") ?? "AXUnknown"
        let title = AX.string(element, "AXTitle") ?? AX.string(element, "AXDescription") ?? AX.string(element, "AXHelp")
        let value = AX.string(element, "AXValue")
        var childDepth = depth
        if !ComputerText.isPlainContainer(role: role, title: title, value: value) {
            refs.append(element)
            budget -= 1
            lines.append(ComputerText.line(ref: refs.count, depth: depth, role: role, title: title, value: value, frame: AX.frame(element)))
            childDepth += 1
        }
        let children = AX.children(element, "AXChildren")
        for child in children.prefix(200) { walk(child, depth: childDepth, into: &lines, budget: &budget) }
    }

    // MARK: - Actions

    private func click(_ target: ComputerText.Request.Target, button: String, count: Int) throws -> String {
        let count = max(1, min(count, 3))
        if case .ref(let ref) = target, button == "left" {
            let element = try element(ref)
            let actions = AX.actions(element)
            // AXPress and AXOpen need no pointer and work on covered elements; a real click is the fallback.
            let action = count == 2 && actions.contains("AXOpen") ? "AXOpen" : count == 1 && actions.contains("AXPress") ? "AXPress" : nil
            if let action, AXUIElementPerformAction(element, action as CFString) == .success {
                return "Pressed [\(ref)] (\(action))."
            }
        }
        let point = try point(for: target)
        Input.click(at: point, right: button == "right", count: count)
        return "Clicked \(button) \(count == 1 ? "" : "\(count)× ")at \(Int(point.x)),\(Int(point.y))."
    }

    private func element(_ ref: Int) throws -> AXUIElement {
        guard ref >= 1, ref <= refs.count else { throw ComputerError("No element [\(ref)]. Ask machine_tree again; refs last until the next tree.") }
        return refs[ref - 1]
    }

    private func point(for target: ComputerText.Request.Target) throws -> CGPoint {
        switch target {
        case .point(let point): return point
        case .ref(let ref):
            guard let frame = AX.frame(try element(ref)), frame.width > 0 else { throw ComputerError("Element [\(ref)] has no position on screen.") }
            return CGPoint(x: frame.midX, y: frame.midY)
        }
    }
}

let helperVersion = "1"
