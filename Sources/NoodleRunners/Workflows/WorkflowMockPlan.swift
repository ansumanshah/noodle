import Foundation
import NoodleCore

/// A workflow rewritten for a local run: mocked steps replaced by stand-ins, service images swapped, and a line per
/// step saying whether it runs for real, mocked or skipped. Pure; the caller writes the text to a private file.
public struct WorkflowMockPlan: Equatable, Sendable {
    public enum Mark: String, Sendable { case real, mocked, skipped }
    public struct Line: Equatable, Sendable {
        public var job: String
        public var step: String
        public var mark: Mark
        public var why: String?
        public var text: String { "\(mark.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))\(job) / \(step)" + (why.map { " (\($0))" } ?? "") }
    }

    public var yaml: String
    public var lines: [Line]
    /// Problems that stop the run before it starts: missing names, mocks that match no step.
    public var problems: [String]

    /// Marks a stand-in step's name, so the runner's own output says which steps were mocked.
    public static let mockedPrefix = "[mocked] ", skippedPrefix = "[skipped] "

    public static func make(yaml: String, mocks: WorkflowMocks, job: String? = nil) -> WorkflowMockPlan {
        var text = WorkflowLines(yaml)
        let all = WorkflowSteps.steps(yaml: yaml), steps = all.filter { job == nil || $0.job == job }
        var problems = WorkflowNames.find(yaml: yaml).missing(in: mocks).map { "\($0) has no fake value in the mock file" }
            + refusals(yaml: yaml, steps: all)
        for mock in mocks.steps where !all.contains(where: { $0.matches(mock.match) }) {
            problems.append("the mock for \(mock.match) matches no step")
        }
        var lines: [Line] = []
        // Replace from the bottom up, so earlier line numbers stay right.
        for step in steps.reversed() {
            guard let mock = mocks.steps.first(where: { step.matches($0.match) }) else {
                lines.append(Line(job: step.job, step: step.label, mark: .real)); continue
            }
            lines.append(Line(job: step.job, step: step.label, mark: mock.skip ? .skipped : .mocked, why: mock.why))
            text.lines.replaceSubrange(step.lines, with: standIn(step, mock, in: text))
        }
        for (service, image) in mocks.services.sorted(by: { $0.key < $1.key }) {
            let changed = text.settingServiceImage(service, image)
            if changed == nil { problems.append("the stand-in for service \(service) matches no service") }
            text = changed ?? text
        }
        return WorkflowMockPlan(yaml: text.text, lines: lines.reversed(), problems: problems)
    }

    /// The lines that replace a mocked step: same id, a marked name, and a script that does what the mock says.
    static func standIn(_ step: WorkflowStep, _ mock: WorkflowMocks.Step, in text: WorkflowLines) -> [String] {
        let pad = WorkflowLines.pad(step.column)
        // `-` then spaces up to the step's own key column, so kept keys line up with the new ones.
        var out = [WorkflowLines.pad(step.dash) + "-" + WorkflowLines.pad(max(1, step.column - step.dash - 1))
                   + "name: " + KubeYAML.quote((mock.skip ? skippedPrefix : mockedPrefix) + step.label)]
        if let id = step.id { out.append(pad + "id: " + KubeYAML.quote(id)) }
        // The stand-in runs when, where and with the environment the real step would have.
        let lines = Array(step.lines)
        for key in keptKeys {
            guard let line = lines.first(where: { WorkflowLines.keyColumn(text.lines[$0]) == step.column && WorkflowLines.key(text.lines[$0]) == key })
            else { continue }
            let first = text.lines[line]
            // The step's first line also carries the dash; keep only the key part.
            out.append(line == step.lines.lowerBound ? pad + first.dropFirst(step.column) : first)
            out += text.block(line).map { text.lines[$0] }
        }
        var script: [String]
        if mock.skip {
            script = ["echo " + shellQuote("Skipped on this Mac" + (mock.why.map { ": " + $0 } ?? "."))]
        } else {
            // Every kind of line break splits: a bare \r inside a line would start a new workflow line on GitHub.
            script = mock.run.map { $0.components(separatedBy: .newlines) } ?? []
            for (key, value) in mock.outputs.sorted(by: { $0.key < $1.key }) {
                script.append("echo " + shellQuote("\(key)=\(value)") + " >> \"$GITHUB_OUTPUT\"")
            }
            if let code = mock.exit, code != 0 { script.append("exit \(code)") }
            if script.isEmpty { script = ["true"] }
        }
        out.append(pad + "shell: bash")
        out.append(pad + "run: |")
        out += script.map { WorkflowLines.pad(step.column + 2) + $0 }
        return out
    }

    /// Keys of the real step a stand-in keeps.
    static let keptKeys = ["if", "env", "working-directory", "continue-on-error", "timeout-minutes"]

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

extension WorkflowLines {
    /// Swaps the `image:` of every job's service of this name (or one written as just an image). Nil when no job has it.
    func settingServiceImage(_ service: String, _ image: String) -> WorkflowLines? {
        var copy = self, changed = false
        for (_, line) in jobs {
            guard let services = child(line, "services"), let entry = child(services, service),
                  let target = child(entry, "image") ?? (Self.value(lines[entry]).isEmpty ? nil : entry) else { continue }
            let old = copy.lines[target]
            let comment = Self.split(comment: String(old.dropFirst(Self.keyColumn(old)).drop { $0 != ":" }.dropFirst())).comment
            copy.lines[target] = String(old.prefix(Self.keyColumn(old))) + (target == entry ? service : "image") + ": " + KubeYAML.quote(image) + comment
            changed = true
        }
        return changed ? copy : nil
    }
}
