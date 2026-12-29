import Foundation
import NoodleCore

/// Spreadsheet cells for the columns and rows already on screen.
enum DataCSV {
    static func encode(columns: [String], rows: [[JSONValue]]) -> String {
        var text = columns.map { field(.string($0)) }.joined(separator: ",") + "\n"
        for row in rows {
            text += row.map(field).joined(separator: ",") + "\n"
        }
        return text
    }

    private static let ignored = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
    private static let operators = CharacterSet(charactersIn: "=+-@＝＋－＠")
    private static let separators = CharacterSet(charactersIn: ",;\"\r\n\t")

    private static func field(_ value: JSONValue) -> String {
        switch value {
        case .null: return ""
        case .bool(let flag): return flag ? "true" : "false"
        case .int, .double: return RowGrid.Cell.raw(value)
        case .string(let text): return quoted(text)
        case .array, .object:
            return quoted((try? String(decoding: value.jsonData(), as: UTF8.self)) ?? String(describing: value))
        }
    }

    private static func quoted(_ text: String) -> String {
        if text.isEmpty { return "\"\"" }
        // Some importers ignore a leading tab, space or byte-order mark before a formula.
        let first = text.unicodeScalars.first { !ignored.contains($0) }
        let formula = first.map(operators.contains) == true && Double(text)?.isFinite != true
        let safe = formula ? "'" + text : text
        guard safe.rangeOfCharacter(from: separators) != nil else { return safe }
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
