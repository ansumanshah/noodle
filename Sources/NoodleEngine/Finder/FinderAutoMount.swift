import Foundation
import NoodleCore
import os

/// `show_in_finder`: puts Noodle in Finder's Locations when the engine starts, with the same command a person would run.
/// Off by default, and then it costs one setting lookup.
public enum FinderAutoMount {
    static let timeout: Duration = .seconds(30)
    private static let running = OSAllocatedUnfairLock<Process?>(uncheckedState: nil)

    /// Lets a mount that is under way finish (it takes under a second), so a stop can remove it instead of missing it.
    static func waitForMount(atMost limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while running.withLockUnchecked({ $0?.isRunning == true }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public static func startIfEnabled(paths: NoodlePaths) {
        guard VMSettings.load(paths: paths).showInFinder == true else { return }
        guard let cli = Engine.commandLineURL() else { return note("the noodle command is not beside noodled") }
        let process = Process()
        process.executableURL = cli
        process.arguments = ["finder", "mount"]
        process.environment = ProcessInfo.processInfo.environment.merging(["NOODLE_HOME": paths.root.path]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice   // its errors go to the engine's own log
        let expiry = Task { [weak process] in
            try await Task.sleep(for: timeout, tolerance: .seconds(1))
            process?.terminate()
        }
        process.terminationHandler = { finished in
            expiry.cancel()
            running.withLockUnchecked { $0 = nil }
            if finished.terminationStatus != 0 { note("exit \(finished.terminationStatus)") }
        }
        do {
            try process.run()
            running.withLockUnchecked { $0 = process }
        } catch { expiry.cancel(); note("\(error)") }
    }

    private static func note(_ reason: String) {
        FileHandle.standardError.write(Data("noodled: could not show Noodle in Finder: \(reason)\n".utf8))
    }
}
