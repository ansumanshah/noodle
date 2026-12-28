import Foundation

extension DataWriter {
    /// One measure for SQL Server, which neither groups by nor adds up what a question inside a question finds. The rows are picked first and counted after that.
    func serverMeasure(_ measure: DataMeasure, _ source: DataSource, head: [String], keys: [String], conditions: [String], steps: (start: String, count: Int)?) throws -> String {
        let what: String = switch measure.count {
        case .rows: "1"
        case .people: try source.person()
        case .sum, .average, .median, .min, .max: try number(measure, source)
        }
        let picked = "select \((head + (steps.map { ["\($0.start) bucket"] } ?? []) + ["\(what) x"]).joined(separator: ", ")) from \(source.sql) where \(clause(conditions))"
        let grouped = keys.isEmpty ? "" : " group by \(keys.joined(separator: ", "))"
        guard let steps else {
            guard measure.count == .median else { return "select \((keys + ["\(added(measure)) v"]).joined(separator: ", ")) from (\(picked)) picked\(grouped)" }
            // The middle comes beside every row of its group, the same each time.
            let over = keys.isEmpty ? "" : "partition by \(keys.joined(separator: ", "))"
            let middle = "select \((keys + ["percentile_cont(0.5) within group (order by x) over (\(over)) middle"]).joined(separator: ", ")) from (\(picked)) picked"
            return "select \((keys + ["max(middle) v"]).joined(separator: ", ")) from (\(middle)) middles\(grouped)"
        }
        guard measure.count != .median else { throw DataRefusal("average_per does not go with a median") }
        // Days without anyone count as zero.
        let buckets = "select \((keys + ["\(added(measure)) w"]).joined(separator: ", ")) from (\(picked)) picked group by \((keys + ["bucket"]).joined(separator: ", "))"
        return "select \((keys + ["\(engine.one) * sum(w) / \(steps.count) v"]).joined(separator: ", ")) from (\(buckets)) buckets\(grouped)"
    }

    private func added(_ measure: DataMeasure) -> String {
        switch measure.count {
        case .rows: engine.allRows
        case .people: "count(distinct x)"
        // Whole numbers would be added up as whole numbers of 32 bits, and averaged without what is after the point.
        case .sum: "sum(x + cast(0 as bigint))"
        case .average: "avg(\(engine.one) * x)"
        default: "\(measure.count.rawValue)(x)"
        }
    }
}
