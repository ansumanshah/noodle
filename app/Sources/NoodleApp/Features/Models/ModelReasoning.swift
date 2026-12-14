import Foundation

/// A reasoning model's thinking travels inside the reply text: `reasoning_content` is wrapped in two private marks
/// by the stream, and think tags the model writes itself are read the same way.
struct ModelReasoning: Equatable {
    static let open = "\u{E000}", close = "\u{E001}"

    var reasoning = ""
    var answer = ""
    /// The last block is still open: the model is thinking now.
    var thinking = false

    init(_ text: String) {
        var rest = Substring(Self.marked(text))
        var blocks: [Substring] = []
        while let start = rest.range(of: Self.open) {
            answer += rest[..<start.lowerBound]
            rest = rest[start.upperBound...]
            guard let end = rest.range(of: Self.close) else {
                blocks.append(rest)
                thinking = true
                rest = ""
                break
            }
            blocks.append(rest[..<end.lowerBound])
            rest = rest[end.upperBound...]
        }
        answer += rest
        reasoning = blocks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !blocks.isEmpty { answer = String(answer.drop(while: \.isWhitespace)) }
    }

    /// Turns the model's own `<think>` tags into marks. A tag counts only where a template puts it: opening the
    /// reply, or a closing tag alone on its line when the template already opened the block in the prompt.
    private static func marked(_ text: String) -> String {
        let start = text.drop(while: \.isWhitespace)
        // Half an opening tag is still arriving: show nothing yet.
        if !start.isEmpty, start.count < 7, "<think>".hasPrefix(start) { return "" }
        if start.hasPrefix("<think>") {
            let body = start.dropFirst(7)
            guard let end = body.range(of: "</think>") else { return open + body }
            return open + body[..<end.lowerBound] + close + body[end.upperBound...]
        }
        guard !text.contains(open), let end = text.range(of: "</think>"), !text[..<end.lowerBound].contains("<think>"),
              end.lowerBound == text.startIndex || text[text.index(before: end.lowerBound)] == "\n",
              end.upperBound == text.endIndex || text[end.upperBound] == "\n" else { return text }
        return open + text[..<end.lowerBound] + close + text[end.upperBound...]
    }

    /// "Thinking… 12 s" while it streams, "Thought for 12 s" after; no number when none was timed.
    static func title(thinking: Bool, seconds: Double?) -> String {
        let whole = seconds.map { Int(max(0, $0)) }
        if thinking { return whole.map { String(localized: "Thinking… \($0) s") } ?? String(localized: "Thinking…") }
        return whole.map { String(localized: "Thought for \($0) s") } ?? String(localized: "Thought")
    }
}
