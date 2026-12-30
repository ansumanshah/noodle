import AppKit
import SwiftUI

/// A deterministic background-only host for verifying the real workspace without activation.
/// Normal launches continue to use the SwiftUI window scene.
@MainActor
enum BackgroundMainWindow {
    private static var requested = false
    private static var retainedWindow: NSWindow?

    static func presentIfRequested() {
        guard !requested, !Relaunch.isMenuBarOnly,
              ProcessInfo.processInfo.environment["NOODLE_NO_ACTIVATE"] != nil else { return }
        requested = true
        DispatchQueue.main.async {
            // Automatic scene creation, if it completed, owns the existing window.
            if let existing = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && $0.identifier?.rawValue.hasPrefix("main") == true
            }) {
                // AppKit restores the user's saved frame ("NSWindow Frame main-AppWindow-1") over `.defaultSize`.
                // Demo captures need the default size and must not overwrite that saved frame.
                if AppEnvironment.shared.demo {
                    existing.setFrameAutosaveName("")
                    existing.setFrame(NSRect(origin: existing.frame.origin, size: DemoFlags.windowSize), display: false)
                }
                existing.orderBack(nil)
                debug("reused main window behind existing windows")
                return
            }
            let window = makeWindow(env: AppEnvironment.shared)
            retainedWindow = window
            window.orderBack(nil)
            debug("created real workspace behind existing windows")
        }
    }

    /// The workspace draws its header beside the traffic lights, just like the normal SwiftUI scene.
    static func makeWindow(env: AppEnvironment) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Noodle"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.identifier = NSUserInterfaceItemIdentifier("main-background-verification")
        window.isReleasedWhenClosed = false
        window.contentMinSize = WorkspaceStyle.minWindowSize
        window.contentView = NSHostingView(rootView:
            RootView(env: env)
                .background(MainWindowVisibilityReader().frame(width: 0, height: 0))
                .preferredColorScheme(env.demo && ProcessInfo.processInfo.environment["NOODLE_DEMO_LIGHT"] == "1" ? .light : nil))
        // Match the SwiftUI scene’s outer frame, including the title bar.
        window.setFrame(NSRect(origin: .zero, size: env.demo ? DemoFlags.windowSize : WorkspaceStyle.defaultWindowSize), display: false)
        window.center()
        return window
    }

    private static func debug(_ message: String) {
        guard ProcessInfo.processInfo.environment["NOODLE_DEBUG"] != nil else { return }
        FileHandle.standardError.write(Data("background launch: \(message)\n".utf8))
    }
}
