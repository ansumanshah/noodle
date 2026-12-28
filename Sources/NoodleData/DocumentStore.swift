import Foundation

/// A database of documents: no SQL, no fixed columns. It only has to list, sample and hand over its documents.
protocol DocumentStore: Sendable {
    func collections() async throws -> [DocumentCollection]
    /// Documents picked at random, whole. They show which fields there are. `rows` may be corrected on the way.
    func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int)
    /// Every document, only these fields, in the order given.
    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws
    /// nil when the database does not say.
    func canWrite() async throws -> Bool?
    func close() async
    /// How long a copy is good for.
    var keptFor: Duration { get }
}
extension DocumentStore { var keptFor: Duration { DocumentReader.keptFor } }

struct DocumentCollection: Sendable {
    var name: String
    var rows: Int
    /// A view is not counted: that would run it. Then `rows` is a guess.
    var isCounted = true
    /// The one field that tells documents apart, where the database has one.
    var key: [String]?
}

enum DocumentValue: Sendable, Hashable {
    case null, bool(Bool), int(Int64), double(Double), text(String)
    /// Milliseconds since 1970.
    case time(Int64)
    case fields([Field])
    /// Lists and bytes. Nothing is counted in them.
    case other

    struct Field: Sendable, Hashable { var name: String; var value: DocumentValue }

    /// From what `JSONSerialization` makes.
    init(json: Any?) {
        switch json {
        case let text as String: self = .text(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) } else if CFNumberIsFloatType(number) || (number.int64Value < 0) != (number.doubleValue < 0) { self = .double(number.doubleValue) } else { self = .int(number.int64Value) }
        case let object as [String: Any]: self = .fields(object.sorted { $0.key < $1.key }.map { Field(name: $0.key, value: DocumentValue(json: $0.value)) })
        case nil, is NSNull: self = .null
        default: self = .other
        }
    }

    subscript(path: ArraySlice<String>) -> DocumentValue {
        guard let first = path.first else { return self }
        guard case .fields(let fields) = self, let found = fields.first(where: { $0.name == first }) else { return .null }
        return found.value[path.dropFirst()]
    }

    /// `2026-12-01 09:30:00.250` in UTC, as SQLite writes it.
    static func stamp(_ milliseconds: Int64) -> String {
        func floor(_ a: Int64, _ b: Int64) -> (Int64, Int64) { let r = ((a % b) + b) % b; return ((a - r) / b, r) }
        let (days, inDay) = floor(milliseconds, 86_400_000)
        // Days to a date: Howard Hinnant's civil_from_days, for any year.
        let (era, dayOfEra) = floor(days + 719_468, 146_097)
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100), shifted = (5 * dayOfYear + 2) / 153
        let (day, month) = (dayOfYear - (153 * shifted + 2) / 5 + 1, shifted < 10 ? shifted + 3 : shifted - 9)
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        guard (0...9999).contains(year) else { return "" }
        var text = "", rest = inDay
        text.reserveCapacity(23)
        func put(_ number: Int64, _ digits: Int) { let shown = String(number); for _ in shown.count..<max(digits, shown.count) { text.append("0") }; text += shown }
        put(year, 4); text += "-"; put(month, 2); text += "-"; put(day, 2); text += " "
        put(rest / 3_600_000, 2); rest %= 3_600_000; text += ":"
        put(rest / 60_000, 2); rest %= 60_000; text += ":"
        put(rest / 1000, 2); text += "."; put(rest % 1000, 3)
        return text
    }
}

extension DocumentValue {
    /// About what it takes in memory.
    var size: Int {
        switch self {
        case .text(let text): 16 + text.utf8.count
        case .fields(let fields): fields.reduce(16) { $0 + $1.name.utf8.count + $1.value.size }
        default: 9
        }
    }
}

extension [DocumentField] {
    /// The paths to ask a server for. A field that is a word in one document and an object in another is asked for once, whole: servers refuse both at once.
    var asked: [[String]] {
        let all = Set(map(\.path))
        return map(\.path).filter { path in !(1..<Swift.max(1, path.count)).contains { all.contains(Array<String>(path.prefix($0))) } }
    }
}
