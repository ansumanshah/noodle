import Darwin
import Foundation

/// What a trial is doing now. In a terminal the line counts the seconds, so a long step never looks stuck.
/// In a file or a pipe each step is one line.
final class TryProgress {
    private let quiet: Bool, live: Bool
    private var text = "", began = ContinuousClock.now, drawn = ""

    init(quiet: Bool) {
        self.quiet = quiet
        live = isatty(STDERR_FILENO) == 1 && ProcessInfo.processInfo.environment["TERM"] != "dumb"
    }

    func begin(_ step: String) {
        end()
        guard !quiet else { return }
        (text, began) = (step, .now)
        if live { tick() } else { fputs(step + "…\n", stderr) }
    }

    /// Changes the words of the step under way, only where the line can be written over.
    func update(_ step: String) {
        guard live, !text.isEmpty else { return }
        text = step
        tick()
    }

    func tick() {
        guard live, !text.isEmpty else { return }
        let line = Self.line(text, seconds: Int((ContinuousClock.now - began).components.seconds))
        guard line != drawn else { return }
        drawn = line
        fputs("\r\u{1b}[2K" + line, stderr)
    }

    /// Leaves the line as it is and goes to the next one.
    func end() {
        if live, !text.isEmpty { fputs("\n", stderr) }
        (text, drawn) = ("", "")
    }

    /// Short enough for one row of a terminal: a wrapped line cannot be written over.
    static func line(_ text: String, seconds: Int) -> String {
        (text.count > 60 ? text.prefix(59) + "…" : text + "…") + (seconds < 2 ? "" : " \(seconds) s")
    }

    /// What the wait after the start is for.
    static func waiting(for services: [String]) -> String {
        switch services.count {
        case 0: "Checking that they stay up"
        case 1...3: "Waiting for " + services.joined(separator: ", ")
        default: "Waiting for \(services.count) services"
        }
    }

    /// Eight times the same line says no more than once.
    static func collapsed(_ log: String) -> String {
        var lines: [(text: Substring, count: Int)] = []
        for line in log.split(separator: "\n", omittingEmptySubsequences: false) {
            if lines.last?.text == line { lines[lines.count - 1].count += 1 } else { lines.append((line, 1)) }
        }
        return lines.map { $0.count == 1 ? String($0.text) : "\($0.text) (\($0.count) times)" }.joined(separator: "\n")
    }
}
