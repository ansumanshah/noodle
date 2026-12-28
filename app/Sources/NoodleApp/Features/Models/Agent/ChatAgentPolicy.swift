import Foundation

/// How much the person approves before a step runs in the agent's container.
enum ChatAgentApproval: String, CaseIterable, Identifiable, Sendable {
    case everything, writes, free
    var id: String { rawValue }

    var label: String {
        switch self {
        case .everything: String(localized: "Ask for every command")
        case .writes: String(localized: "Ask for writes and network")
        case .free: String(localized: "Run freely in the container")
        }
    }
}

/// The caps on one agent run. Each one is named in the UI when it is hit.
struct ChatAgentLimits: Equatable, Sendable {
    var commandSeconds = 60
    /// The same limit with a toolchain, where installing packages and first builds take longer.
    var buildSeconds = 300
    var outputBytes = 16_000
    var steps = 25
    /// Model rounds per message; above `steps` would never matter, so it only has to be larger.
    var rounds = 30
}

/// One step the model asked for, already checked.
enum ChatAgentAction: Equatable, Sendable {
    case run(command: String)
    case read(path: String)
    case write(path: String, content: String)
    case list(path: String)
}

enum ChatAgentPolicy {
    /// Programs that only read and cannot start another program or write a file, whatever their flags. A command made
    /// only of these, joined by pipes, with no redirect, chaining or substitution, skips the "writes" prompt. Everything
    /// else may write or reach the network, so it asks. Left out on purpose: env, xargs, find, awk, sed, tee, sort, uniq,
    /// tree, file, tar, git, less and man (each can run a program or write a file with the right flags).
    static let readOnlyPrograms: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "pwd", "echo", "stat", "du", "df",
        "cut", "tr", "diff", "cmp", "which", "uname", "whoami", "id", "basename", "dirname", "realpath",
        "sha256sum", "md5sum", "true", "false",
    ]

    static func needsApproval(_ action: ChatAgentAction, level: ChatAgentApproval) -> Bool {
        switch (level, action) {
        case (.free, _): false
        case (_, .read), (_, .list): false
        case (_, .write): true
        case (.everything, .run): true
        case (.writes, .run(let command)): !isReadOnly(command)
        }
    }

    static func isReadOnly(_ command: String) -> Bool {
        let forbidden = [">", "<", ";", "&", "`", "$", "\\", "\n", "\r", "\"", "'"]
        guard command.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 }),
              !forbidden.contains(where: command.contains) else { return false }
        let segments = command.split(separator: "|", omittingEmptySubsequences: false)
        return segments.allSatisfy { segment in
            let words = segment.split(separator: " ")
            guard let program = words.first.map(String.init), readOnlyPrograms.contains(program) else { return false }
            // No program here writes through a flag, but an output flag is never worth the guess.
            return !words.dropFirst().contains { $0.hasPrefix("-o") || $0.hasPrefix("--output") }
        }
    }

    /// Why a command deserves a closer look before Allow: hidden lines, length, or characters that change how it reads.
    static func warnings(_ command: String) -> [String] {
        var result: [String] = []
        let lines = command.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        if lines > 1 { result.append(String(localized: "This command has \(lines) lines. Read all of them.")) }
        if command.count > 200 { result.append(String(localized: "This command is long (\(command.count) characters).")) }
        if command.unicodeScalars.contains(where: isInvisible) {
            result.append(String(localized: "This command contains invisible or direction-changing characters, shown as <U+…>."))
        }
        return result
    }

    /// The command with invisible and direction-changing characters written out, so what is shown is what runs.
    static func visible(_ command: String) -> String {
        command.unicodeScalars.map { isInvisible($0) ? "<U+\(String($0.value, radix: 16, uppercase: true))>" : String($0) }.joined()
    }

    /// `visible` for file content, where Windows line endings are normal.
    static func visibleLines(_ text: String) -> String { visible(text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }.joined(separator: "\n")) }

    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF, 0x00AD, 0x061C: true
        default: scalar.properties.generalCategory == .format || (scalar.value < 0x20 && scalar != "\n" && scalar != "\t")
        }
    }
}
