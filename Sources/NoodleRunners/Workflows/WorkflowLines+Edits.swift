import Foundation

/// The line edits suggestions make. Each returns nil when the file is not shaped as expected, so nothing is guessed.
extension WorkflowLines {
    /// Replaces the job's `runs-on` (one line, or a key with a block list) with `value`, keeping a trailing comment.
    func settingRunsOn(job: Int, to value: String) -> WorkflowLines? {
        guard let line = child(job, "runs-on") else { return nil }
        var copy = self
        let old = lines[line]
        let comment = Self.split(comment: String(old.dropFirst(Self.keyColumn(old) + "runs-on:".count))).comment
        copy.lines.replaceSubrange(line..<block(line).upperBound, with: [String(old.prefix(Self.keyColumn(old))) + "runs-on: " + value + comment])
        return copy
    }

    /// Adds `timeout-minutes` below the job's `runs-on`.
    func addingTimeout(job: Int, minutes: Int) -> WorkflowLines? {
        guard let line = child(job, "runs-on") else { return nil }
        var copy = self
        copy.insert([Self.pad(Self.keyColumn(lines[line])) + "timeout-minutes: \(minutes)"], at: block(line).upperBound)
        return copy
    }

    /// Adds a top-level block above `jobs:` (and above comments that sit on it), followed by a blank line.
    func addingTop(_ block: [String]) -> WorkflowLines? {
        guard var index = top("jobs") else { return nil }
        while index > 0, lines[index - 1].trimmingCharacters(in: .whitespaces).hasPrefix("#") { index -= 1 }
        var copy = self
        copy.insert(block + [""], at: index)
        return copy
    }

    /// The `cache` input for a setup action, read from the job's commands. Nil when the tool is unclear.
    static func cacheInput(uses: String, steps: String) -> (action: String, input: String)? {
        let action = String(uses.prefix { $0 != "@" })
        let input: String?
        switch action {
        case "actions/setup-node":
            input = steps.contains("pnpm") ? "pnpm" : steps.contains("yarn") ? "yarn"
                : ["npm ci", "npm install", "npm i ", "npm run", "npm test"].contains { steps.contains($0) } ? "npm" : nil
        case "actions/setup-python":
            input = steps.contains("poetry") ? "poetry" : steps.contains("pipenv") ? "pipenv" : steps.contains("pip install") ? "pip" : nil
        case "actions/setup-java":
            input = steps.contains("gradle") ? "gradle" : steps.contains("mvn") ? "maven" : steps.contains("sbt ") ? "sbt" : nil
        default: input = nil
        }
        return input.map { (action, $0) }
    }

    /// Adds `with: cache:` to the job's first setup step that has none. `steps`: the job's step text, lowercased.
    func addingCache(job: Int, steps: String) -> (action: String, input: String, edited: WorkflowLines)? {
        guard let stepsLine = child(job, "steps") else { return nil }
        for i in block(stepsLine) where Self.key(lines[i]) == "uses" {
            let uses = Self.value(lines[i]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).lowercased()
            guard let found = Self.cacheInput(uses: uses, steps: steps) else { continue }
            let column = Self.keyColumn(lines[i])
            // The step item: the nearest `- ` line at or above `uses` whose key sits at the same column.
            guard let start = (stepsLine...i).reversed().first(where: {
                lines[$0].dropFirst(Self.indent(lines[$0])).hasPrefix("- ") && Self.keyColumn(lines[$0]) == column
            }) else { continue }
            let item = [start] + block(start, item: true).filter { Self.keyColumn(lines[$0]) == column }
            var copy = self
            if let with = item.first(where: { Self.key(lines[$0]) == "with" }) {
                guard Self.value(lines[with]).isEmpty, child(with, "cache") == nil else { return nil }
                copy.insert([Self.pad(childColumn(with, unit: unit)) + "cache: " + found.input], at: with + 1)
            } else {
                copy.insert([Self.pad(column) + "with:", Self.pad(column + unit) + "cache: " + found.input], at: block(i).upperBound)
            }
            return (found.action, found.input, copy)
        }
        return nil
    }
}
