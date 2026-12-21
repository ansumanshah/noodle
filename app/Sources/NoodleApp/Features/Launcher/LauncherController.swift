import AppKit
import SwiftUI

/// Owns the panel. Nothing here exists until the shortcut is first pressed.
@MainActor final class LauncherController {
    private(set) static var shared: LauncherController?
    static var isStreaming: Bool { shared?.model.state.isStreaming ?? false }
    nonisolated static let openArgument = "--open-launcher"
    private static let fade = Duration.milliseconds(150)

    let model: LauncherModel
    private let panel: LauncherPanel
    private var dismissal: Task<Void, Never>?

    /// The menu bar copy stays small: it starts the full app, which opens the launcher.
    static func toggle() {
        if Relaunch.isMenuBarOnly {
            AppEnvironment.shared.showMainWindow(extraArguments: [openArgument])
            return
        }
        let controller = shared ?? LauncherController()
        shared = controller
        controller.toggle()
    }

    private init() {
        model = LauncherModel(store: ModelsPage.sharedStore(demo: AppEnvironment.shared.demo))
        panel = LauncherPanel(size: LauncherMetrics.window)
        let host = NSHostingView(rootView: LauncherView(model: model, openInChat: { LauncherController.shared?.openInChat() },
                                                        openLibrary: { LauncherController.shared?.openLibrary() }))
        host.sizingOptions = []
        panel.contentView = host
        panel.onDismiss = { [weak self] in self?.dismiss() }
        panel.onOpenInChat = { [weak self] in self?.openInChat() }
        panel.onNew = { [weak self] in self?.model.clear() }
    }

    private func toggle() {
        if model.state.visible, panel.isKeyWindow {
            dismiss()
        } else {
            show()
        }
    }

    private func show() {
        dismissal?.cancel()
        if !model.state.visible { place() }
        panel.makeKeyAndOrderFront(nil)
        model.state.show()
        Task { await model.refresh() }
    }

    /// Upper middle of the screen the pointer is on.
    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let size = LauncherMetrics.window
        let top = area.maxY - area.height * LauncherMetrics.topInset
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: max(area.minY, top - size.height),
                              width: size.width, height: size.height), display: false)
    }

    /// The window leaves as the fade ends, so later typing goes to the app underneath.
    private func dismiss() {
        guard model.state.visible else { return }
        model.state.hide()
        let wait = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .zero : Self.fade
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    func openInChat() {
        if !model.turns.isEmpty, model.export() == nil { return }
        dismiss()
        QuickAsk.open()
    }

    func openLibrary() {
        dismiss()
        AppEnvironment.shared.showMainWindow(.route(.library))
    }
}
