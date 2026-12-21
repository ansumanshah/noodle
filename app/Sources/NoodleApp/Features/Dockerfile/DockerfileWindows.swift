import AppKit
import SwiftUI

/// One window per Dockerfile. AppKit windows, so the app delegate can open them before any SwiftUI scene exists.
@MainActor final class DockerfileWindows: NSObject, DockerfilePresenting, NSWindowDelegate {
    static let live = DockerfileWindows()
    private var windows: [URL: NSWindow] = [:]

    func present(_ file: URL) {
        let file = file.standardizedFileURL
        if let window = windows[file] { show(window); return }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = file.lastPathComponent
        window.subtitle = file.deletingLastPathComponent().path
        window.representedURL = file
        window.identifier = NSUserInterfaceItemIdentifier("dockerfile")
        window.isReleasedWhenClosed = false
        window.contentMinSize = WorkspaceStyle.minWindowSize
        window.contentView = NSHostingView(rootView: DockerfileView(store: DockerfileStore(file: file))
            .environment(\.productTone, WorkspaceStyle.containers)
            .tint(WorkspaceStyle.containers.base)
            .buttonStyle(.neutralAction))
        window.delegate = self
        windows[file] = window
        window.center()
        show(window)
    }

    private func show(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        // Test runs stay behind whatever the user is doing.
        if ProcessInfo.processInfo.environment["NOODLE_NO_ACTIVATE"] != nil {
            window.orderBack(nil)
        } else {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func relaunchFullApp(arguments: [String]) {
        AppEnvironment.shared.showMainWindow(extraArguments: arguments)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
    }
}
