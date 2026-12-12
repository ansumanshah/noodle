import SwiftUI
import AppKit

/// Tracks this page's actual window without activating it. Occluded, minimized and closed
/// windows cancel the page task, so Kubernetes adds no polling while it is out of sight.
struct KubernetesWindowVisibility: NSViewRepresentable {
    let changed: @MainActor (Bool) -> Void
    func makeNSView(context: Context) -> VisibilityView { VisibilityView(changed: changed) }
    func updateNSView(_ nsView: VisibilityView, context: Context) { nsView.changed = changed }
    static func dismantleNSView(_ nsView: VisibilityView, coordinator: ()) { nsView.stop() }

    final class VisibilityView: NSView {
        var changed: @MainActor (Bool) -> Void
        init(changed: @escaping @MainActor (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { return nil }
        private var observers: [any NSObjectProtocol] = []
        private func removeObservers() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            if let window {
                observers.append(NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateVisibility() }
                })
                observers.append(NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stop() }
                })
            }
            updateVisibility()
        }
        private func updateVisibility() {
            let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
            Task { @MainActor in changed(visible) }
        }
        func stop() {
            removeObservers()
            Task { @MainActor in changed(false) }
        }
    }
}
