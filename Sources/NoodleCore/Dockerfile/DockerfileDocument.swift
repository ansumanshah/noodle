import Foundation

/// One Dockerfile instruction. Line numbers are 1-based physical lines of the file.
public struct DockerfileInstruction: Sendable, Equatable {
    /// Upper-cased, as `RUN` or `FROM`.
    public let keyword: String
    /// Everything after the keyword, with continuation lines joined by a space and comment lines inside dropped.
    public let arguments: String
    public let line: Int
    /// The last physical line, including any heredoc body.
    public let endLine: Int
    /// Bodies of `<<EOF` heredocs, in order.
    public let heredocs: [String]
    /// Index of the `FROM` stage this belongs to; -1 before the first `FROM`.
    public let stage: Int

    /// Leading `--flag` tokens, such as `--mount=type=cache,target=/root/.npm`.
    public var flags: [String] { split.flags }
    /// The arguments after the flags.
    public var body: String { split.body }
    /// The shell text a RUN executes, heredoc bodies included.
    public var script: String { ([body] + heredocs).joined(separator: "\n") }

    private var split: (flags: [String], body: String) {
        var rest = Substring(arguments)
        var flags: [String] = []
        while true {
            rest = rest.drop { $0.isWhitespace }
            guard rest.hasPrefix("--") else { break }
            let token = rest.prefix { !$0.isWhitespace }
            flags.append(String(token))
            rest = rest.dropFirst(token.count)
        }
        return (flags, String(rest))
    }
}

/// A Dockerfile split into instructions. Handles parser directives (`# escape=`), line continuations, comment lines,
/// heredocs and `FROM … AS name` stages. It does not expand variables.
public struct DockerfileDocument: Sendable {
    /// Physical lines without line endings.
    public let lines: [String]
    public let instructions: [DockerfileInstruction]

    public init(_ text: String) {
        // A byte order mark would hide the first keyword.
        // Split on the "\n" scalar: Swift treats "\r\n" as one Character, so a Character split would keep CRLF files whole.
        let lines = (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text).components(separatedBy: "\n").map { line in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        self.lines = lines
        instructions = Self.parse(lines, escape: Self.escapeCharacter(lines))
    }

    public var stages: [DockerfileStage] { DockerfileStage.stages(of: instructions) }

    /// Parser directives sit in the first comment lines; only a backtick changes the escape character.
    private static func escapeCharacter(_ lines: [String]) -> Character {
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { break }
            let directive = trimmed.dropFirst().replacingOccurrences(of: " ", with: "").lowercased()
            if directive == "escape=`" { return "`" }
            if !directive.contains("=") { break }
        }
        return "\\"
    }

    private static func isSkippable(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    private static func parse(_ lines: [String], escape: Character) -> [DockerfileInstruction] {
        var result: [DockerfileInstruction] = []
        var stage = -1
        var index = 0
        while index < lines.count {
            if isSkippable(lines[index]) { index += 1; continue }
            let start = index
            var parts: [String] = []
            while index < lines.count {
                var line = Substring(lines[index])
                while line.last?.isWhitespace == true { line = line.dropLast() }
                guard line.last == escape else { parts.append(String(line)); break }
                parts.append(String(line.dropLast()))
                index += 1
                while index < lines.count, isSkippable(lines[index]) { index += 1 }
            }
            let end = min(index, lines.count - 1)
            index = end + 1
            let logical = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            let keyword = String(logical.prefix { !$0.isWhitespace }).uppercased()
            let arguments = logical.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)
            var heredocs: [String] = []
            var last = end
            if ["RUN", "COPY", "ADD"].contains(keyword) {
                for marker in heredocMarkers(arguments) {
                    var body: [String] = []
                    while index < lines.count {
                        let line = lines[index]
                        index += 1
                        let candidate = marker.stripsTabs ? String(line.drop { $0 == "\t" }) : line
                        if candidate == marker.word { break }
                        body.append(line)
                    }
                    heredocs.append(body.joined(separator: "\n"))
                    last = index - 1
                }
            }
            if keyword == "FROM" { stage += 1 }
            result.append(DockerfileInstruction(keyword: keyword, arguments: arguments, line: start + 1, endLine: last + 1,
                                                heredocs: heredocs, stage: stage))
        }
        return result
    }

    private static let heredoc = try? NSRegularExpression(pattern: #"(?<!\S)\d*(?<!<)<<(-?)(["']?)([A-Za-z_][A-Za-z0-9_]*)\2(?!<)"#)

    /// `<<EOF`, `<<-EOF`, `<<"EOF"`, optionally after a file descriptor, at the start of a word (BuildKit's rule, so `$((1<<N))` is arithmetic); a here-string (`<<<`) or a marker inside quotes is not a heredoc.
    static func heredocMarkers(_ arguments: String) -> [(word: String, stripsTabs: Bool)] {
        guard let heredoc else { return [] }
        let text = arguments as NSString
        return heredoc.matches(in: arguments, range: NSRange(location: 0, length: text.length)).compactMap { match -> (word: String, stripsTabs: Bool)? in
            let before = text.substring(to: match.range.location)
            var quote: Character?
            for character in before where character == "\"" || character == "'" {
                if quote == nil { quote = character } else if quote == character { quote = nil }
            }
            return quote == nil ? (text.substring(with: match.range(at: 3)), match.range(at: 1).length > 0) : nil
        }
    }
}
