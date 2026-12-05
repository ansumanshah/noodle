import AppKit
import NoodleCore

extension AppDelegate {
    /// Opened from the disk image or a Gatekeeper translocated copy, setup would point at a path that disappears.
    func warnIfTemporaryLocation() {
        guard InstallLocation.isTemporary(Bundle.main.bundlePath) else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Move Noodle to Applications first")
        alert.informativeText = String(localized: "Noodle is running from the disk image or a temporary copy, so setup would stop working later. \(InstallLocation.advice)")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Continue Anyway"))
        if alert.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
    }
}
