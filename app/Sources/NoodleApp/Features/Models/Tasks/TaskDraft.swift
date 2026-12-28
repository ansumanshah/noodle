import Foundation
import NoodleAgent

/// What the person asked for in a new task.
struct TaskDraft: Equatable, Identifiable {
    static let budgets: [Double] = [0.5, 1, 2, 5, 10, 20], limits = [10, 20, 40, 60, 120]
    /// One New Task sheet at a time.
    var id: Int { 0 }
    var folder = ""
    var task = ""
    var model = AgentSandbox.defaultModel
    var budget = 1.0
    var minutes = 20

    var agent: AgentProgram { AgentProgram(model: model) }
    /// A model installed on this Mac, not one of Anthropic's or OpenAI's.
    var isLocal: Bool { !AgentSandbox.pricedModels.contains(model) }

    var arguments: [String] {
        ["agent", "run", folder, "--task", task]
            + (isLocal ? ["--local", model] : ["--model", model, "--budget", String(format: "%.2f", budget)])
            + ["--timeout", "\(minutes)m", "--json"]
    }
    /// `claude-opus-5-6` as "Opus 5.6", `gpt-6.2-sol` as "GPT-6.2 Sol".
    static func name(_ model: String) -> String {
        let words = model.split(separator: "-").dropFirst()
        if model.hasPrefix("gpt-"), let version = words.first { return (["GPT-" + version] + words.dropFirst().map(\.capitalized)).joined(separator: " ") }
        guard let first = words.first else { return model }
        return first.capitalized + " " + words.dropFirst().joined(separator: ".")
    }
    var isReady: Bool { !folder.isEmpty && !task.allSatisfy(\.isWhitespace) }
}

extension TaskDraft {
    /// The same task once more. A limit chosen in Terminal that the sheet does not offer becomes the usual one.
    init(again task: AgentRunMeta) {
        // A session from Terminal is recorded with this in front.
        let words = task.task.replacing(/^Interactive session(:\s)?/, with: "")
        self.init(folder: task.folder, task: words, model: task.model)
        // A Claude model this version no longer offers is not a model on this Mac.
        if isLocal, task.local != true { model = AgentSandbox.defaultModel }
        if Self.budgets.contains(task.budgetUSD) { budget = task.budgetUSD }
        let used = task.timeoutSeconds / 60
        minutes = Self.limits.contains(used) ? used : isLocal ? 60 : 20
    }
}

extension TaskDraft {
    /// Claude Code ends a model's error with advice about the address it was given, which is the inside of the sandbox here.
    static func explained(_ summary: String) -> String {
        guard let match = summary.wholeMatch(of: /API Error: \d{3} (.+?)(?: This is a server-side issue.*)?/.dotMatchesNewlines()) else { return summary }
        return String(localized: "The model answered with an error: \(String(match.1))")
    }
}

/// What a finished task changed, as it will be applied: the page shows exactly these bytes.
struct TaskChanges: Equatable, Sendable {
    let patch: Data
    let findings: [AgentPatchReview.Finding]
    let text: String
    let coloured: AttributedString
    static let shownBytes = 200_000

    init(patch: Data) {
        self.patch = patch
        findings = AgentPatchReview.findings(in: String(decoding: patch, as: UTF8.self))
        text = AgentPatchReview.display(patch.prefix(Self.shownBytes))
        coloured = TaskLog.coloured(text)
    }
    var isCut: Bool { patch.count > Self.shownBytes }
}

/// Shown in the New Task sheet when the key does not look like one.
struct TaskKeyError: LocalizedError {
    var agent = AgentProgram.claude
    var errorDescription: String? { String(localized: "That does not look like an API key from \(agent.company). Copy the whole key, on one line.") }
}
