import Foundation
import NoodleCore

enum DataCSV {
    enum Format { case csv, clipboard }

    static func encode(columns: [String], rows: [[JSONValue]], format: Format = .csv) -> String {
        let separator = format == .csv ? "," : "\t"
        var text = columns.map { field(.string($0), format) }.joined(separator: separator) + "\n"
        for row in rows {
            text += row.map { field($0, format) }.joined(separator: separator) + "\n"
        }
        return text
    }

    private static let ignored = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
    private static let operators = CharacterSet(charactersIn: "=+-@＝＋－＠")
    private static let separators = CharacterSet(charactersIn: ",;\"\r\n\t")

    private static func field(_ value: JSONValue, _ format: Format) -> String {
        let text: String
        switch value {
        case .null: return ""
        case .bool(let flag): return flag ? "true" : "false"
        case .int, .double: return RowGrid.Cell.raw(value)
        case .string(let string): text = string
        case .array, .object:
            text = (try? String(decoding: value.jsonData(), as: UTF8.self)) ?? String(describing: value)
        }
        if text.isEmpty { return "\"\"" }
        // Some importers ignore a leading tab, space or byte-order mark before a formula.
        let first = text.unicodeScalars.first { !ignored.contains($0) }
        let formula = first.map(operators.contains) == true && Double(text)?.isFinite != true
        let safe = formula ? "'" + text : text
        if format == .clipboard {
            // A pasted row uses tabs and line breaks to move between cells. Keep embedded ones inside the cell.
            let line = safe.replacingOccurrences(of: "\t", with: "\\t")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\n", with: "\\n")
            // Spreadsheets strip quotes around a pasted cell, which would bring a formula back.
            return first == "\"" ? quoted(line) : line
        }
        guard safe.rangeOfCharacter(from: separators) != nil else { return safe }
        return quoted(safe)
    }

    private static func quoted(_ safe: String) -> String {
        "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
