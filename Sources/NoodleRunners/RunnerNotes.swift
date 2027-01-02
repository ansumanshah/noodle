import Foundation

/// The runners helper writes its notes to the state file in English, because the command line is English. The app
/// puts them into the Mac's language here, when it shows them. A line this does not know stays as written.
public enum RunnerNotes {
    public static let engineStopped = "The Noodle engine is not running; Linux jobs wait. Run `noodle start`."
    public static let signInRetrying = "GitHub did not accept the sign-in; retrying"
    public static let signInStopped = "Stopped: GitHub rejected the saved sign-in three times. "
        + "Sign in again (the token needs the repo scope), then run `noodle runners start`."
    public static let noSignIn = "No GitHub sign-in found. Sign in under Settings and turn on \"Also use for git clone and runners\"."
    public static func downloading(repo: String) -> String { "\(repo): downloading the macOS runner; jobs start once it is in place." }
    public static func cannotStart(repo: String, kind: RunnerKind, reason: String) -> String {
        "\(repo): cannot start a \(kind.rawValue) runner: \(reason)"
    }
    public static func limited(seconds: Int) -> String { "GitHub is limiting requests; waiting \(seconds) s" }

    /// Every line of a note, each in the Mac's language.
    public static func shown(_ written: String) -> String {
        written.split(separator: "\n", omittingEmptySubsequences: false).map { translation(of: String($0)) ?? String($0) }
            .joined(separator: "\n")
    }

    /// Nil for a line the helper does not write.
    static func translation(of line: String) -> String? {
        fixed(line) ?? hold(line) ?? repoNote(line) ?? machine(line)
    }

    private static func fixed(_ line: String) -> String? {
        if line == engineStopped { return String(localized: "The Noodle engine is not running; Linux jobs wait. Run `noodle start`.") }
        if line == signInRetrying { return String(localized: "GitHub did not accept the sign-in; retrying") }
        if line == noSignIn {
            return String(localized: "No GitHub sign-in found. Sign in under Settings and turn on \"Also use for git clone and runners\".")
        }
        if let m = line.wholeMatch(of: /cannot read the runner repo list (.+) \((.+)\)\. Fix or remove the file; nothing was changed\./) {
            return String(localized: "cannot read the runner repo list \(String(m.1)) (\(String(m.2))). Fix or remove the file; nothing was changed.")
        }
        if line == signInStopped {
            return String(localized: "Stopped: GitHub rejected the saved sign-in three times. Sign in again (the token needs the repo scope), then run `noodle runners start`.")
        }
        if let m = line.wholeMatch(of: /GitHub is limiting requests; waiting (\d+) s/) {
            return String(localized: "GitHub is limiting requests; waiting \(String(m.1)) s")
        }
        if let m = line.wholeMatch(of: /The runner cache folder (.+) is missing, so Linux jobs wait\. Connect its drive, or run .+/) {
            return String(localized: "The runner cache folder \(String(m.1)) is missing, so Linux jobs wait. Connect its drive, or run `noodle runners cache path --reset` to keep caches inside Noodle again.")
        }
        if let m = line.wholeMatch(of: /The runner folder (.+) is missing, so jobs wait\. Connect its drive, or run .+/) {
            return String(localized: "The runner folder \(String(m.1)) is missing, so jobs wait. Connect its drive, or run `noodle runners folder --reset` to use this Mac again.")
        }
        return nil
    }

    /// The reason after "Holding new jobs: ".
    private static func hold(_ line: String) -> String? {
        if line == "this Mac is low on memory" { return String(localized: "this Mac is low on memory") }
        if let m = line.wholeMatch(of: /(\d+) GB free on the Noodle volume, needs (\d+) GB/) {
            return String(localized: "\(String(m.1)) GB free on the Noodle volume, needs \(String(m.2)) GB")
        }
        if let m = line.wholeMatch(of: /([\d.]+ GB) free on the Linux disk, needs ([\d.]+ GB)/) {
            return String(localized: "\(String(m.1)) free on the Linux disk, needs \(String(m.2))")
        }
        return nil
    }

    /// Notes that start with "owner/repo".
    private static func repoNote(_ line: String) -> String? {
        if let m = line.wholeMatch(of: /(\S+) is public now, so it gets no runners: .+/) {
            let repo = String(m.1)
            return String(localized: "\(repo) is public now, so it gets no runners: a pull request from a fork could run code here. Make it private, or run `noodle runners add \(repo) --allow-public` to accept that.")
        }
        guard let m = line.wholeMatch(of: /([^\s:]+\/[^\s:]+): (.+)/) else { return nil }
        let repo = String(m.1), rest = String(m.2)
        if rest.hasPrefix("macOS jobs wait because this repo is not enabled") {
            return String(localized: "\(repo): macOS jobs wait because this repo is not enabled for them. Run `noodle runners add \(repo) --macos`.")
        }
        if let m = rest.wholeMatch(of: /jobs asking for (.+) wait: this Mac has Xcode (.+)\./) {
            return String(localized: "\(repo): jobs asking for \(String(m.1)) wait: this Mac has Xcode \(String(m.2)).")
        }
        if let m = rest.wholeMatch(of: /jobs asking for (.+) wait: this Mac has no Xcode selected\./) {
            return String(localized: "\(repo): jobs asking for \(String(m.1)) wait: this Mac has no Xcode selected.")
        }
        if let m = rest.wholeMatch(of: /jobs asking for (.+) wait: Noodle's (Linux|macOS) runners have only (.+)\./) {
            return String(localized: "\(repo): jobs asking for \(String(m.1)) wait: Noodle's \(String(m.2)) runners have only \(String(m.3)).")
        }
        if let m = rest.wholeMatch(of: /(Linux|macOS) runners keep failing to start(?:: (.*?))?\. Trying again in (\d+) s\./) {
            let kind = String(m.1), wait = String(m.3)
            let why = m.2.map { translation(of: String($0)) ?? String($0) } ?? String(localized: "no output")
            return String(localized: "\(repo): \(kind) runners keep failing to start: \(why). Trying again in \(wait) s.")
        }
        if rest == "downloading the macOS runner; jobs start once it is in place." {
            return String(localized: "\(repo): downloading the macOS runner; jobs start once it is in place.")
        }
        if let m = rest.wholeMatch(of: /cannot start a (linux|macos) runner: (.*)/) {
            let kind = m.1 == "linux" ? "Linux" : "macOS", why = translation(of: String(m.2)) ?? String(m.2)
            return String(localized: "\(repo): cannot start a \(kind) runner: \(why)")
        }
        return (apiProblem(rest) ?? machine(rest)).map { "\(repo): \($0)" }
    }

    private static func apiProblem(_ text: String) -> String? {
        if let m = text.wholeMatch(of: /GitHub answered (\d+)\./), let code = Int(m.1) {
            return RunnerAPIError.http(code).errorDescription
        }
        switch text {
        case "GitHub refused the request: the saved sign-in needs the repo scope and admin access to this repository.":
            return RunnerAPIError.forbidden.errorDescription
        case "The organization uses single sign-on. Approve this sign-in for it on GitHub, under Settings, Developer settings, Personal access tokens.":
            return RunnerAPIError.singleSignOn.errorDescription
        case "Could not reach GitHub.": return RunnerAPIError.network.errorDescription
        case "GitHub answered with more than Noodle reads.": return RunnerAPIError.tooLarge.errorDescription
        default: return nil
        }
    }

    /// The macOS base machine's notes.
    private static func machine(_ line: String) -> String? {
        if let m = line.wholeMatch(of: /The macOS runner base machine (.+) is missing or incomplete, so .+/) {
            return String(localized: "The macOS runner base machine \(String(m.1)) is missing or incomplete, so macOS jobs wait. Connect its drive, or run `noodle runners macos-vm --reset`.")
        }
        if let m = line.wholeMatch(of: /The macOS runner base machine (.+) is suspended, so .+/) {
            return String(localized: "The macOS runner base machine \(String(m.1)) is suspended, so macOS jobs wait. Start it and shut it down.")
        }
        if let m = line.wholeMatch(of: /The macOS runner base machine (.+) is running, so .+/) {
            return String(localized: "The macOS runner base machine \(String(m.1)) is running, so macOS jobs wait until it shuts down.")
        }
        if let m = line.wholeMatch(of: /The macOS runner base machine (.+) wants more than half .+/) {
            return String(localized: "The macOS runner base machine \(String(m.1)) wants more than half of this Mac's memory, so macOS jobs wait.")
        }
        if let m = line.wholeMatch(of: /Cannot clone the macOS runner base machine: (.+)\. It must be on an APFS drive\./) {
            return String(localized: "Cannot clone the macOS runner base machine: \(String(m.1)). It must be on an APFS drive.")
        }
        return nil
    }
}
