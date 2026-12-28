import Foundation
import NoodleCore

extension TerminalLaunch {
    /// `noodle debug CONTAINER`, so the app and Terminal open, refuse and clean up a debug shell the same way.
    static func debugShell(noodle: URL, home: URL?, containerID: String,
                           inherited: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        var env = inherited
        env["NOODLE_HOME"] = home?.path ?? env["NOODLE_HOME"]
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        return Self(executable: noodle.path, arguments: [DebugShell.command, containerID],
                    environment: env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }, managedDocker: nil, endsItself: true)
    }
}

extension TerminalSession {
    /// The container to open a debug shell for: this pane ended because the container has no shell.
    var containerWithoutShell: String? { noShell ? launch?.guestCleanup?.containerID : nil }
}

extension TerminalWorkspace {
    /// Opens a debug shell in a new tab. The pane that found no shell goes away with it.
    func openDebugShell(containerID: String, title: String, closing pane: (tab: TerminalTab, id: UUID)? = nil) {
        // Without the command line tool the pane says that this file is missing.
        let noodle = CLI.locate() ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/noodle")
        open(.debugShell(noodle: noodle, home: home, containerID: containerID), title: title)
        if let pane, pane.tab.closePane(pane.id) { closeTab(pane.tab.id) }
    }
}
