import Foundation
import NoodleCore

/// One change worth making to a workflow file, with the whole edited text ready to write.
public struct WorkflowSuggestion: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case runHere = "run-here", fallback, concurrency, timeout, permissions, cache
    }
    public var file: String
    public var job: String?
    public var kind: Kind
    public var title: String
    public var reason: String
    public var before: String
    public var after: String

    /// Stable across runs while the job and file keep their names, so `--apply` can name it.
    public var id: String { ([file, kind.rawValue] + (job.map { [$0] } ?? [])).joined(separator: ":") }
    public var diff: String { LineDiff.unified(file: file, before: before, after: after) }
}

/// Suggestions for a workflow file. Pure: reads text, returns edits; the caller shows the diff and writes on confirmation.
public enum WorkflowSuggest {
    /// GitHub's hosted runner a job falls back to when this Mac is off.
    static func hosted(for labels: String) -> String { labels.contains(RunnerLabels.macosLabel) ? "macos-latest" : "ubuntu-latest" }

    public static func suggestions(yaml: String, file: String, xcodeMajor: String? = nil) -> [WorkflowSuggestion] {
        guard let doc = (try? KubeYAML.parse(yaml))?.first, let jobs = doc["jobs"] as? [String: Any] else { return [] }
        let text = WorkflowLines(yaml)
        func make(_ kind: WorkflowSuggestion.Kind, _ job: String?, _ title: String, _ reason: String, _ edited: WorkflowLines?) -> WorkflowSuggestion? {
            guard let edited, edited != text else { return nil }
            return WorkflowSuggestion(file: file, job: job, kind: kind, title: title, reason: reason, before: yaml, after: edited.text)
        }
        var out: [WorkflowSuggestion] = []
        let findings = Dictionary(WorkflowCheck.check(yaml: yaml, file: file, xcodeMajor: xcodeMajor).map { ($0.job, $0) }) { a, _ in a }
        for (id, line) in text.jobs {
            guard let job = jobs[id] as? [String: Any], job["uses"] == nil else { continue }
            let steps = WorkflowCheck.text(job["steps"]).lowercased()
            if let finding = findings[id], let labels = finding.suggestion, [.hosted, .needsMacOS, .macOSForNothing, .other].contains(finding.kind) {
                let mac = labels.contains(RunnerLabels.macosLabel)
                out += [make(.runHere, id, "Run \(id) on this Mac",
                             "\(finding.kind.rawValue). Noodle's \(mac ? "macOS" : "Linux") runner answers to runs-on: \(labels)."
                                + (mac ? " The repo needs macOS jobs turned on: noodle runners add <owner/repo> --macos." : ""),
                             text.settingRunsOn(job: line, to: labels))].compactMap { $0 }
                // A job that works on GitHub today falls back to the same runner; one that needs another kind gets the usual one.
                let original = [.hosted, .macOSForNothing].contains(finding.kind) ? job["runs-on"] as? String : nil
                out += [make(.fallback, id, "Run \(id) on this Mac, or on GitHub when it is off",
                             fallbackReason, text.settingRunsOn(job: line, to: fallback(labels, hosted: original ?? hosted(for: labels))))].compactMap { $0 }
            } else if findings[id]?.kind == .ready {
                let labels = "[" + WorkflowCheck.labels(job["runs-on"]).joined(separator: ", ") + "]"
                out += [make(.fallback, id, "Send \(id) to GitHub when this Mac is off", fallbackReason,
                             text.settingRunsOn(job: line, to: fallback(labels, hosted: hosted(for: labels))))].compactMap { $0 }
            }
            if job["timeout-minutes"] == nil {
                let minutes = WorkflowCheck.labels(job["runs-on"]).contains { $0.contains("mac") } ? 60 : 30
                out += [make(.timeout, id, "Stop \(id) after \(minutes) minutes",
                             "Without timeout-minutes GitHub waits 360 minutes, and a stuck job holds a runner that long.",
                             text.addingTimeout(job: line, minutes: minutes))].compactMap { $0 }
            }
            if let cache = text.addingCache(job: line, steps: steps) {
                out += [make(.cache, id, "Cache \(cache.input) downloads in \(id)",
                             "\(cache.action) can keep the \(cache.input) download cache between runs, so installs skip most of the network.",
                             cache.edited)].compactMap { $0 }
            }
        }
        if doc["concurrency"] == nil, WorkflowCheck.text(doc["on"]).contains("pull_request") {
            out += [make(.concurrency, nil, "Cancel older runs of a pull request",
                         "A new push to a pull request makes the run for the previous push useless. This cancels it, so runners go to the newest code. "
                            + "Pushes to branches still finish.",
                         text.addingTop(concurrencyBlock(unit: text.unit)))].compactMap { $0 }
        }
        let allText = WorkflowCheck.text(jobs).lowercased()
        let setsPermissions = jobs.values.contains { ($0 as? [String: Any])?["permissions"] != nil }
        if doc["permissions"] == nil, !setsPermissions, !writeMarks.contains(where: { allText.contains($0) }) {
            out += [make(.permissions, nil, "Give the workflow's token read-only access",
                         "Without permissions, the GITHUB_TOKEN can get write access to the whole repo. "
                            + "Nothing here seems to push, release or comment, so read is enough. A job that needs more can name it.",
                         text.addingTop(["permissions:", WorkflowLines.pad(text.unit) + "contents: read"]))].compactMap { $0 }
        }
        return out
    }

    /// Steps that need more than read access: they push, release, comment, log in with OIDC, push images, upload
    /// code scanning results or attestations, or call the API. Read-only permissions would break them, so no suggestion.
    static let writeMarks = ["git push", "gh release", "gh pr ", "gh issue", "gh api", "action-gh-release", "create-pull-request",
                             "deploy-pages", "upload-pages-artifact", "github-script", "semantic-release", "changesets/action",
                             "id-token", "docker push", "build-push-action", "codeql", "sarif", "attest", "packages: write"]
        + WorkflowMockStarter.outsideActions.map(\.prefix) + WorkflowMockStarter.outsideCommands.map(\.text)

    /// Why an edited file must not be written, or nil: it must read back with the same jobs, and keep every anchor
    /// (`&name`) that an alias (`*name`) still uses.
    public static func refusal(before: String, after: String) -> String? {
        func jobs(_ text: String) -> [String]? {
            ((try? KubeYAML.parse(text))?.first?["jobs"] as? [String: Any]).map { $0.keys.sorted() }
        }
        guard let edited = jobs(after) else { return "the edited file does not read as a workflow" }
        guard edited == jobs(before) else { return "the edit would change which jobs the workflow has" }
        for anchor in names(in: before, marker: "&") where !names(in: after, marker: "&").contains(anchor) {
            if names(in: after, marker: "*").contains(anchor) { return "the edit removes the anchor &\(anchor) that *\(anchor) still uses" }
        }
        return nil
    }

    /// `&name` or `*name` tokens after a space or colon, so `a&b` in a value does not count.
    static func names(in text: String, marker: Character) -> Set<String> {
        var found = Set<String>()
        var previous: Character = " "
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            if c == marker, previous == " " || previous == ":" || previous == "[" || previous == "," {
                let name = text[text.index(after: index)...].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                if !name.isEmpty { found.insert(String(name)) }
            }
            previous = c
            index = text.index(after: index)
        }
        return found
    }

    static let fallbackReason = "GitHub cannot see whether this Mac is on. Set the repository variable NOODLE_RUNNERS to off "
        + "(Settings, Secrets and variables, Actions, Variables) and these jobs go to GitHub's runners until you remove it."

    /// `runs-on` that picks this Mac unless the repo variable says otherwise.
    static func fallback(_ labels: String, hosted: String) -> String {
        let list = labels.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).split(separator: ",")
            .map { "\"" + $0.trimmingCharacters(in: .whitespaces) + "\"" }.joined(separator: ",")
        return "${{ vars.NOODLE_RUNNERS == 'off' && '\(hosted)' || fromJSON('[\(list)]') }}"
    }

    static func concurrencyBlock(unit: Int) -> [String] {
        let pad = WorkflowLines.pad(unit)
        return ["concurrency:", pad + "group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.ref }}",
                pad + "cancel-in-progress: ${{ github.event_name == 'pull_request' }}"]
    }
}
