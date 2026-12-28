import Foundation
import NoodleCore

/// Choices or an address that do not work, in words a person and the model can both act on.
public struct DataRefusal: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The server answered, and which of its databases to ask is a person's choice.
public struct DataPlaces: Error, LocalizedError, Equatable, Sendable {
    /// The database that was asked and has no tables; empty when the address named none.
    public let asked: String
    public let names: [String]
    public init(asked: String, names: [String]) { self.asked = asked; self.names = names }
    public var errorDescription: String? {
        let list = names.prefix(12).joined(separator: ", ")
        return asked.isEmpty ? String(localized: "There are several databases here. Add one after the host in the address: \(list).")
            : String(localized: "This login can read no tables in \(asked). Other databases here: \(list).")
    }
}

/// The choices behind an answer. The model fills them in once; after that a person changes them and code writes the SQL again.
public struct DataPlan: Equatable, Sendable {
    public enum Kind: String, Sendable { case numbers, retention, funnel }
    public enum Span: String, CaseIterable, Sendable { case day, week, month }
    public enum Combine: String, Sendable { case divide, percent }

    public var kind: Kind
    public var title: String
    public var measures: [DataMeasure] = []
    public var combine: Combine?
    public var per: Span?
    public var by: [DataSplit] = []
    public var period: DataPeriod?
    public var compareWith: DataPeriod?
    public var lowestFirst = false
    public var limit: Int?
    /// Retention: who starts, what counts as coming back, and between which days.
    public var start: DataStep?
    public var back: DataStep?
    public var fromDay = 0
    public var toDay = 0
    /// Funnel.
    public var steps: [DataStep] = []
    public var withinDays: Int?

    public init(kind: Kind, title: String) { self.kind = kind; self.title = title }
}

/// Both days included, as `2026-12-01`.
public struct DataPeriod: Hashable, Sendable {
    public var from: String
    public var to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}

public struct DataMeasure: Equatable, Sendable {
    public enum Count: String, Sendable { case rows, people, sum, average, median, min, max }
    public enum Until: Equatable, Sendable { case field(String), first(DataStep) }
    public struct DivideBy: Equatable, Sendable {
        public var field: String
        public var values: [String: Double]
    }

    public var name: String
    public var source: String
    public var count: Count
    public var field: String?
    public var conditions: [DataCondition] = []
    public var timeField: String?
    public var anyTime = false
    public var averagePer: DataPlan.Span?
    public var daysFrom: String?
    public var daysTo: Until?
    public var latest: DataStep?
    public var divideBy: DivideBy?

    public init(name: String, source: String, count: Count) { self.name = name; self.source = source; self.count = count }
}

public struct DataStep: Equatable, Sendable {
    public var name: String
    public var source: String
    public var conditions: [DataCondition]
    public var timeField: String?
    public init(name: String = "", source: String, conditions: [DataCondition] = [], timeField: String? = nil) {
        self.name = name; self.source = source; self.conditions = conditions; self.timeField = timeField
    }
}

/// What to split by: a field, or people who did something against people who did not.
public enum DataSplit: Hashable, Sendable {
    case field(String)
    case group(name: String, when: [DataCondition])

    public var label: String {
        switch self {
        case .field(let field): field.split(separator: ".").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? field
        case .group(let name, _): name
        }
    }
}

public enum DataValue: Hashable, Sendable {
    case text(String), number(Double), bool(Bool)
    public var text: String {
        switch self {
        case .text(let text): text
        case .number(let number): number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        case .bool(let bool): bool ? "true" : "false"
        }
    }
}

public indirect enum DataCondition: Hashable, Sendable {
    public enum Op: String, Sendable {
        case `is`, isNot = "is_not", moreThan = "more_than", lessThan = "less_than", atLeast = "at_least", atMost = "at_most"
        case isEmpty = "is_empty", isNotEmpty = "is_not_empty"
        var symbol: String? {
            switch self {
            case .moreThan: ">"
            case .lessThan: "<"
            case .atLeast: ">="
            case .atMost: "<="
            case .is, .isNot, .isEmpty, .isNotEmpty: nil
            }
        }
    }
    public struct Did: Hashable, Sendable {
        public var did: Bool
        public var source: String
        public var conditions: [DataCondition]
        public var times: Int
        public var withinDays: Int?
        public var period: DataPeriod?
    }
    case field(String, Op, [DataValue])
    case did(Did)
}
