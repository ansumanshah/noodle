import SwiftUI

/// Colours one Dockerfile line with the terminal theme's syntax colours. Line by line, so it never needs the parser:
/// comments, then a known instruction keyword, then shell text for RUN, CMD and continuation lines.
enum DockerfileSyntax {
    static let keywords: Set<String> = ["FROM", "RUN", "CMD", "LABEL", "MAINTAINER", "EXPOSE", "ENV", "ADD", "COPY", "ENTRYPOINT",
                                        "VOLUME", "USER", "WORKDIR", "ARG", "ONBUILD", "STOPSIGNAL", "HEALTHCHECK", "SHELL"]
    static let shellKeywords: Set<String> = ["RUN", "CMD", "ENTRYPOINT", "SHELL", "HEALTHCHECK"]

    static func highlight(_ line: String, palette: TerminalPalette) -> AttributedString {
        func part(_ text: some StringProtocol, _ kind: ShellSyntax.Kind) -> AttributedString {
            var part = AttributedString(String(text))
            part.foregroundColor = Color(nsColor: TerminalPalette.nsColor(palette.syntaxHex(for: kind)))
            return part
        }
        func shell(_ text: String) -> AttributedString {
            ShellSyntax.tokenize(text).reduce(into: AttributedString()) { $0.append(part($1.text, $1.kind)) }
        }
        let indent = line.prefix { $0.isWhitespace }
        let rest = line.dropFirst(indent.count)
        if rest.hasPrefix("#") { return part(line, .comment) }
        let word = rest.prefix { !$0.isWhitespace }
        guard keywords.contains(word.uppercased()) else { return shell(line) }
        var result = part(indent, .argument)
        result.append(part(word, .command))
        let arguments = String(rest.dropFirst(word.count))
        if shellKeywords.contains(word.uppercased()) { result.append(shell(arguments)); return result }
        for token in arguments.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if token.offset > 0 { result.append(part(" ", .argument)) }
            let text = token.element
            let kind: ShellSyntax.Kind = text.hasPrefix("--") ? .flag : text.contains("$") ? .variable
                : text.hasPrefix("\"") ? .string : .argument
            result.append(part(text, kind))
        }
        return result
    }
}
