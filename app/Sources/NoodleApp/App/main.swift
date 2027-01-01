import SwiftUI
import Darwin
import NoodleData

/// Command line output and the self-tests, which compare words, stay English whatever the system language.
func speakEnglish() { UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["en"]], forName: UserDefaults.argumentDomain) }

// The app already holds the database clients, so `noodle database` starts it under this second name instead of shipping them twice (ADR 0049).
if CommandLine.arguments.first?.hasSuffix("/noodle-database") == true {
    speakEnglish()
    // No `await` at the top level: it would make the app's own main loop run inside a task.
    Task.detached { exit(await DatabaseAnswer.serve()) }
    dispatchMain()
}

if CommandLine.arguments.contains("--terminal-self-test") {
    speakEnglish()
    exit(TerminalChecks.run())
}

if CommandLine.arguments.contains("--setup-self-test") {
    speakEnglish()
    exit(SetupChecks.run())
}

if CommandLine.arguments.contains(where: { $0.hasPrefix("--welcome-self-test") }) {
    speakEnglish()
    exit(WelcomeChecks.run())
}

if CommandLine.arguments.contains("--menubar-only") {
    MenuBarOnlyApp.main()
} else {
    NoodleApp.main()
}
