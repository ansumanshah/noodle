import AppKit
import Foundation

extension TerminalLauncher {
    /// Matches the container shell path: an executable .command document opened by Terminal.
    @MainActor static func open(machine: String) throws {
        guard let executable = CLI.locate() else {
            throw NSError(domain: "Noodle", code: 127, userInfo: [NSLocalizedDescriptionKey: String(localized: "The noodle command line tool was not found.")])
        }
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-machine-\(UUID().uuidString).command")
        let script = """
        #!/bin/zsh
        /bin/rm -f -- "$0"
        export NOODLE_HOME=\(quote(AppEnvironment.shared.paths.root.path))
        clear
        exec \(quote(executable.path)) machine shell \(quote(machine))
        """
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            guard NSWorkspace.shared.open(url) else {
                throw NSError(domain: "Noodle", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not open Terminal.")])
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
