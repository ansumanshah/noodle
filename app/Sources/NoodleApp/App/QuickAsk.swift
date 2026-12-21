import Foundation

/// "Open the Models chat with the message box ready", for Shortcuts and the launcher.
@MainActor enum QuickAsk {
    nonisolated static let focusArgument = "--focus-composer"

    /// Shows the Models chat with the composer focused. In the menu bar copy this relaunches the full app.
    static func open() {
        ModelComposerFocus.pending = true
        AppEnvironment.shared.showMainWindow(.route(.chat), extraArguments: [focusArgument])
    }
}

/// A focus request the composer picks up when it is on screen, or when it appears.
@MainActor enum ModelComposerFocus {
    static let notification = Notification.Name("ModelComposerFocus")
    static var pending = false { didSet { if pending { NotificationCenter.default.post(name: notification, object: nil) } } }
}
