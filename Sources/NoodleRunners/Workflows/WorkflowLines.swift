import Foundation

/// A workflow file as lines. Edits insert or replace whole lines and leave every other line, comment and blank as it
/// was; nothing goes through a YAML encoder.
/// shortcut: understands block-style YAML as workflows are written (keys, `- ` items, `#` comments). Flow maps
/// (`with: {a: 1}`) and multi-document files are left alone rather than edited.
public struct WorkflowLines: Equatable, Sendable {
    public var lines: [String]
    /// The file used CRLF line ends: lines are read without `\r` and written back with it.
    var crlf = false

    public init(_ text: String) {
        crlf = text.contains("\r\n")
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }
    public var text: String { lines.joined(separator: crlf ? "\r\n" : "\n") }

    static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

    /// Blank lines and comments never end a block.
    static func isBlank(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix("#")
    }

    /// Column where a line's key starts: after the indent and an optional `- `.
    static func keyColumn(_ line: String) -> Int {
        let start = indent(line)
        let rest = line.dropFirst(start)
        guard rest.hasPrefix("- ") else { return start }
        return start + 2 + rest.dropFirst(2).prefix { $0 == " " }.count
    }

    /// The key a line starts (`  - uses: x` gives "uses"), unquoted, or nil for list scalars and comments.
    static func key(_ line: String) -> String? {
        guard !isBlank(line) else { return nil }
        let rest = line.dropFirst(keyColumn(line))
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let after = rest[rest.index(after: colon)...]
        guard after.isEmpty || after.first == " " else { return nil }
        let key = rest[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return key.isEmpty || key.contains(" ") ? nil : key
    }

    /// What follows `key:` on the line, without a trailing comment.
    static func value(_ line: String) -> String {
        let rest = line.dropFirst(keyColumn(line))
        guard let colon = rest.firstIndex(of: ":") else { return "" }
        let after = String(rest[rest.index(after: colon)...])
        return split(comment: after).value
    }

    /// `  x # note` gives ("x", " # note"). A `#` only starts a comment after a space and outside quotes.
    static func split(comment text: String) -> (value: String, comment: String) {
        var quote: Character?
        var previous: Character = " "
        for (offset, c) in text.enumerated() {
            if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == "#", previous == " " {
                let i = text.index(text.startIndex, offsetBy: offset)
                return (text[..<i].trimmingCharacters(in: .whitespaces), " " + text[i...].trimmingCharacters(in: .whitespaces))
            }
            previous = c
        }
        return (text.trimmingCharacters(in: .whitespaces), "")
    }

    /// Lines below `index` that belong to its key: until the next non-blank line at its key column or shallower.
    /// `item`: the whole list item `index` starts (`- uses: x` and its sibling keys), ended at the dash's column.
    /// Trailing blanks and comments stay outside, so an insert at the end lands before them.
    func block(_ index: Int, item: Bool = false) -> Range<Int> {
        let column = item ? Self.indent(lines[index]) : Self.keyColumn(lines[index])
        var end = index + 1, last = index + 1
        while end < lines.count {
            if !Self.isBlank(lines[end]) {
                let depth = Self.indent(lines[end])
                // YAML lets a key's list items sit at the key's own column (`steps:` then `- run: x`).
                let sameColumnItem = !item && depth == column && lines[end].dropFirst(depth).hasPrefix("- ")
                if depth < column || (depth == column && !sameColumnItem) { break }
                last = end + 1
            }
            end += 1
        }
        return (index + 1)..<last
    }

    /// Keys directly under `index`, at the column of its first child.
    func children(_ index: Int) -> [(key: String, line: Int)] {
        let range = block(index)
        guard let first = range.first(where: { !Self.isBlank(lines[$0]) }) else { return [] }
        let column = Self.indent(lines[first])
        return range.compactMap { i in
            guard Self.indent(lines[i]) == column, !lines[i].dropFirst(column).hasPrefix("- "), let key = Self.key(lines[i]) else { return nil }
            return (key, i)
        }
    }

    /// The column children of `index` use, or the parent's column plus `unit` when it has none yet.
    func childColumn(_ index: Int, unit: Int) -> Int {
        block(index).first { !Self.isBlank(lines[$0]) }.map { Self.indent(lines[$0]) } ?? Self.keyColumn(lines[index]) + unit
    }

    func top(_ key: String) -> Int? { lines.indices.first { Self.indent(lines[$0]) == 0 && Self.key(lines[$0]) == key } }

    /// Job ids with their lines, in file order.
    public var jobs: [(key: String, line: Int)] { top("jobs").map(children) ?? [] }

    func child(_ index: Int, _ key: String) -> Int? { children(index).first { $0.key == key }?.line }

    /// The indent step the file uses (the column of the first job), 2 when there is none.
    var unit: Int { jobs.first.map { Self.indent(lines[$0.line]) } ?? 2 }

    mutating func insert(_ new: [String], at index: Int) { lines.insert(contentsOf: new, at: index) }

    static func pad(_ column: Int) -> String { String(repeating: " ", count: column) }
}
