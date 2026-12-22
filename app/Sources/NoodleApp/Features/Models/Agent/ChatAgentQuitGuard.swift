import Foundation

/// When quitting would silently throw away the agent's unapplied changes.
enum ChatAgentQuitGuard {
    /// Ask first only when there are changes waiting, the person is quitting (not the app restarting itself after an
    /// update or a data folder move), and this is not a demo window.
    static func needsConfirmation(unappliedWork: Bool, appIsRelaunching: Bool, demo: Bool) -> Bool {
        unappliedWork && !appIsRelaunching && !demo
    }
}
