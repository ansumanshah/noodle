import Foundation
import NoodleCore

/// One step of a job, with the lines it spans, so a mock can replace exactly those lines.
public struct WorkflowStep: Equatable, Sendable {
    public var job: String
    public var index: Int
    public var id: String?
    public var name: String?
    public var uses: String?
    public var run: String?
    /// The step's own `if:`, kept on a stand-in.
    public var condition: String?
    /// First and past-the-end line of the step item in the file.
    public var lines: Range<Int>
    /// Column of the step's dash, and of its keys, so a stand-in is written at the same depth.
    public var dash: Int
    public var column: Int

    /// What the run output calls the step: its name, else what it uses or runs.
    public var label: String {
        name ?? uses ?? run.map { String($0.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces) } ?? "step \(index + 1)"
    }

    /// A mock names a step by its id, its name, or the action it uses (with or without `@ref`), case ignored.
    public func matches(_ name: String) -> Bool {
        let wanted = name.lowercased()
        let action = uses?.lowercased()
        return id?.lowercased() == wanted || self.name?.lowercased() == wanted
            || action == wanted || action.map { String($0.prefix { $0 != "@" }) } == wanted
    }
}

public enum WorkflowSteps {
    /// Every step of every job, in file order. Jobs that call a reusable workflow have none.
    public static func steps(yaml: String) -> [WorkflowStep] {
        guard let doc = (try? KubeYAML.parse(yaml))?.first, let jobs = doc["jobs"] as? [String: Any] else { return [] }
        let text = WorkflowLines(yaml)
        var out: [WorkflowStep] = []
        for (id, line) in text.jobs {
            guard let parsed = (jobs[id] as? [String: Any])?["steps"] as? [Any], let stepsLine = text.child(line, "steps") else { continue }
            let block = text.block(stepsLine)
            guard let first = block.first(where: { !WorkflowLines.isBlank(text.lines[$0]) }) else { continue }
            let dash = WorkflowLines.indent(text.lines[first])
            let starts = block.filter {
                WorkflowLines.indent(text.lines[$0]) == dash && text.lines[$0].dropFirst(dash).hasPrefix("- ")
            }
            // The parser and the line scan must agree on the count, or a mock could replace the wrong lines.
            guard starts.count == parsed.count else { continue }
            for (index, start) in starts.enumerated() {
                let step = parsed[index] as? [String: Any] ?? [:]
                out.append(WorkflowStep(job: id, index: index, id: step["id"] as? String, name: step["name"] as? String,
                                        uses: step["uses"] as? String, run: step["run"] as? String, condition: step["if"] as? String,
                                        lines: start..<text.block(start, item: true).upperBound, dash: dash,
                                        column: WorkflowLines.keyColumn(text.lines[start])))
            }
        }
        return out
    }
}
