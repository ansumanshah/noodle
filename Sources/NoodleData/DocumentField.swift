import Foundation

/// A field as a column: `address.city` becomes `address_city`.
struct DocumentField: Sendable, Equatable {
    var name: String
    var path: [String]
    /// As SQLite is told.
    var type: String
    var isAlwaysThere: Bool

    private struct Seen { var bool = 0, int = 0, double = 0, text = 0, times = 0, moments = 0, plain = 0; var all: Int { bool + int + double + text + times } }

    private static let mostFields = 150

    /// The columns a sample of documents adds up to. Fields inside lists are left out: one document has many of them.
    static func found(in documents: [DocumentValue]) -> [DocumentField] {
        var order: [[String]] = [], seen: [[String]: Seen] = [:], objects: [[String]: Int] = [:]
        func look(_ value: DocumentValue, _ path: [String]) {
            if case .fields(let fields) = value {
                objects[path, default: 0] += 1
                if path.count < 4 { for field in fields { look(field.value, path + [field.name]) } }
                return
            }
            var so = seen[path] ?? { order.append(path); return Seen() }()
            switch value {
            case .bool: so.bool += 1
            case .int: so.int += 1
            case .double: so.double += 1
            case .time: so.times += 1
            case .text(let text):
                so.text += 1
                if isTime(text) { so.moments += 1 } else if !text.isEmpty { so.plain += 1 }
            case .null, .fields, .other: break
            }
            seen[path] = so
        }
        for document in documents { look(document, []) }
        func count(_ path: [String]) -> Int { seen[path]?.all ?? 0 }
        let data = namesThatAreData(order, objects, count)
        order.removeAll { path in count(path) == 0 || path.contains(where: isData) || (1...path.count).contains { data.contains(Array(path.prefix($0))) } }
        // The ones most documents have are kept, and they choose their names first: `total` in every document goes before `Total` in one.
        let byUse = order.enumerated().sorted { (count($1.element), $0.offset) < (count($0.element), $1.offset) }.map(\.element).prefix(mostFields)
        let hasID = count(["id"]) > 0
        var taken = Set<String>(), names: [[String]: String] = [:]
        for path in byUse {
            // `_id` is `id` everywhere else, unless the documents have one of their own.
            let name = path == ["_id"] && !hasID ? "id" : path.joined(separator: "_").replacingOccurrences(of: ".", with: "_")
            guard !name.isEmpty else { continue }
            names[path] = ([name] + (2...9).map { "\(name)_\($0)" }).first { taken.insert($0.lowercased()).inserted }
        }
        return order.compactMap { path in
            guard let so = seen[path], let name = names[path] else { return nil }
            let type = if so.bool == so.all { "BOOLEAN" } else if so.int == so.all { "INTEGER" } else if so.int + so.double == so.all { "REAL" } else if so.times + so.text == so.all, so.plain == 0, so.times + so.moments > 0 { "DATETIME" } else if so.text == so.all { "TEXT" } else { "" }
            return DocumentField(name: name, path: path, type: type, isAlwaysThere: so.all == documents.count)
        }
    }

    // MARK: Names that are data

    /// Some apps keep `{"members": {"ann@example.com": true}}`. Those names are values, and names of columns are shown to Claude.
    static func isData(_ name: String) -> Bool {
        name.contains("@") || name.count(where: \.isNumber) >= 5 || (name.count >= 12 && name.allSatisfy(\.isHexDigit) && name.contains(where: \.isNumber))
    }

    /// An object whose fields are hardly ever the same is a list by name. A field only a few documents have inside an object may be a value too.
    private static func namesThatAreData(_ paths: [[String]], _ objects: [[String]: Int], _ count: ([String]) -> Int) -> Set<[String]> {
        var inside: [[String]: [String: Int]] = [:], found = Set<[String]>()
        for path in paths where path.count > 1 {
            for depth in 1..<path.count { inside[Array(path.prefix(depth))] = (inside[Array(path.prefix(depth))] ?? [:]).merging([path[depth]: count(path)]) { max($0, $1) } }
        }
        for (object, fields) in inside {
            let there = objects[object] ?? 0
            // `{"hours": {"Priya Shah": 38, "Tom Reed": 40}}` is a list of people.
            if fields.count >= 2, fields.keys.allSatisfy({ $0.contains(" ") }), DataSchema.lookPersonal(Array(fields.keys), in: object.last ?? "") { found.insert(object); continue }
            if fields.count >= 4, Double(fields.values.reduce(0, +)) < 0.3 * Double(fields.count * there) { found.insert(object) }
            if there >= 50 { for (name, times) in fields where times < 5 { found.insert(object + [name]) } }
        }
        return found
    }

    /// `2026-12-01`, or that with a time after it.
    static func isTime(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard bytes.count == 10 || (16...35).contains(bytes.count) else { return false }
            for (i, byte) in bytes.prefix(10).enumerated() { guard i == 4 || i == 7 ? byte == UInt8(ascii: "-") : (48...57).contains(byte) else { return false } }
            let month = (bytes[5] - 48) * 10 + bytes[6] - 48, day = (bytes[8] - 48) * 10 + bytes[9] - 48
            guard (1...12).contains(month), (1...31).contains(day) else { return false }
            return bytes.count == 10 || ((bytes[10] == UInt8(ascii: "T") || bytes[10] == UInt8(ascii: " ")) && bytes[13] == UInt8(ascii: ":"))
        }
    }
}

/// The sample said what a column holds. A value of another kind found later is not guessed at: it is left out and counted.
struct DocumentFit: Sendable {
    let kind: DataSchema.Column.Kind
    let clock: DataSchema.Column.Clock

    /// nil when the value does not fit.
    func value(_ given: DocumentValue) -> DocumentValue? {
        switch given {
        case .null: return .null
        case .fields, .other: return nil
        case .text(""): return kind == .text || kind == .other ? given : .null
        default: break
        }
        switch kind {
        case .text, .other: return given
        case .bool:
            switch given { case .bool, .int(0), .int(1): return given; default: return nil }
        case .number:
            switch given {
            case .int, .double: return given
            // `Double` also takes words such as "nan" and "infinity".
            case .text(let text): return text.allSatisfy({ $0.isASCII && ($0.isNumber || "+-.eE".contains($0)) }) ? Int64(text).map { .int($0) } ?? Double(text).map { .double($0) } : nil
            default: return nil
            }
        case .day:
            if case .text(let text) = given, text.utf8.count == 10, DocumentField.isTime(text) { return given }
            return nil
        case .time:
            switch (given, clock) {
            case (.text(let text), .text), (.text(let text), .mixed): return DocumentField.isTime(text) ? given : nil
            case (.time, .text), (.time, .mixed): return given
            case (.time(let moment), .milliseconds): return .int(moment)
            case (.time(let moment), .seconds): return .double(Double(moment) / 1000)
            case (.int, _), (.double, _):
                let number = if case .int(let n) = given { Double(n) } else if case .double(let n) = given { n } else { 0.0 }
                // 1980 to 2100, as the sample was read.
                let isSeconds = number > 315e6 && number < 4.1e9, isMilliseconds = number > 315e9 && number < 4.1e12
                guard isSeconds || isMilliseconds else { return nil }
                return switch clock {
                case .mixed: given
                case .text: .time(Int64(isSeconds ? number * 1000 : number))
                case .seconds: isSeconds ? given : .double(number / 1000)
                case .milliseconds: isMilliseconds ? given : .double(number * 1000)
                }
            default: return nil
            }
        }
    }

    func note(_ count: Int, _ column: String) -> String {
        switch kind {
        case .number: String(localized: "Leaves out \(count) values of \(column) that are not numbers.")
        case .time, .day: String(localized: "Leaves out \(count) values of \(column) that are not times like the others.")
        default: String(localized: "Leaves out \(count) values of \(column) that are lists or of another kind.")
        }
    }
}
