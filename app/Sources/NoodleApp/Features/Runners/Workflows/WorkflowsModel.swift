import AppKit
import Foundation
import Observation
import NoodleRunners

/// One suggestion as `noodle workflows suggest --json` gives it.
struct WorkflowSuggestionItem: Decodable, Identifiable, Equatable, Sendable {
    let id, file, job, title, reason, diff: String
}

/// A repo's workflow files on this Mac: suggestions, check, and a local run with mocks. The CLI does every step; this
/// keeps the folder, the last output and the running job.
@MainActor @Observable
final class WorkflowsModel {
    let repo: String
    private(set) var folder: URL?
    private(set) var suggestions: [WorkflowSuggestionItem] = []
    private(set) var workflows: [String] = []
    var workflow = ""
    var job = ""
    private(set) var log: [String] = []
    private(set) var busy = false
    private(set) var running = false
    var note: String?
    private var runTask: Task<Void, Never>?

    private var key: String { "runners.workflows.folder." + repo }

    init(repo: String) {
        self.repo = repo
        folder = UserDefaults.standard.string(forKey: "runners.workflows.folder." + repo).map { URL(fileURLWithPath: $0) }
    }

    func choose(_ url: URL) async {
        folder = url
        UserDefaults.standard.set(url.path, forKey: key)
        await reload()
    }

    private var workflowsFolder: URL? { folder?.appendingPathComponent(".github/workflows") }
    private var workflowURL: URL? { workflow.isEmpty ? nil : workflowsFolder?.appendingPathComponent(workflow) }

    func reload() async {
        guard let folder, let workflowsFolder else { return }
        let names = await blocking { ((try? FileManager.default.contentsOfDirectory(atPath: workflowsFolder.path)) ?? []) }
        workflows = names.filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }.sorted()
        if !workflows.contains(workflow) { workflow = workflows.first ?? "" }
        struct Payload: Decodable { let suggestions: [WorkflowSuggestionItem] }
        do {
            let data = try await CLI.captured(["workflows", "suggest", folder.path, "--json"])
            suggestions = try JSONDecoder().decode(Payload.self, from: data).suggestions
        } catch { note = error.localizedDescription }
    }

    func apply(_ item: WorkflowSuggestionItem) async {
        guard let folder else { return }
        busy = true
        defer { busy = false }
        let result = await CLI.run(["workflows", "suggest", folder.path, "--apply", item.id, "--write"])
        if result.code != 0 { note = result.output.trimmingCharacters(in: .whitespacesAndNewlines) }
        await reload()
    }

    func check() async {
        guard let folder else { return }
        busy = true
        defer { busy = false }
        let result = await CLI.run(["workflows", "check", folder.path], timeout: 300)
        let lines = result.output.split(separator: "\n").map(String.init)
        log = lines.isEmpty && result.code == 0 ? [String(localized: "No mistakes found.")] : lines
    }

    /// Opens the workflow's mock file, writing the starter first when there is none.
    func editMocks() async {
        guard let folder, let workflowURL else { return }
        let file = folder.appendingPathComponent(WorkflowMocks.path(forWorkflow: workflow))
        if !FileManager.default.fileExists(atPath: file.path) {
            busy = true
            let result = await CLI.run(["workflows", "mock", "init", workflowURL.path])
            busy = false
            guard result.code == 0 else { note = result.output.trimmingCharacters(in: .whitespacesAndNewlines); return }
        }
        NSWorkspace.shared.open(file)
    }

    func run() {
        guard let workflowURL, let executable = CLI.locate()?.path else { return }
        let args = ["workflows", "run", workflowURL.path] + (job.isEmpty ? [] : ["--job", job])
        log = []
        running = true
        runTask = Task {
            // One stream, read by one loop, so lines land in the order the CLI wrote them.
            let (lines, sink) = AsyncStream.makeStream(of: String.self)
            let reader = Task { for await line in lines { append(line) } }
            _ = await CLI.stream(executable: executable, args, environment: ProcessInfo.processInfo.environment, timeout: 3_600) { line in
                sink.yield(line)
            }
            sink.finish()
            await reader.value
            running = false
        }
    }

    /// Most lines kept; a long run drops its oldest output.
    static let logLimit = 5_000

    private func append(_ line: String) {
        log.append(line)
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }

    func stop() { runTask?.cancel() }

    /// How a run line reads: a step marked real, mocked or skipped by the plan the CLI prints, else plain output.
    static func mark(_ line: String) -> WorkflowMockPlan.Mark? {
        let word = line.trimmingCharacters(in: .whitespaces).prefix { $0 != " " }
        return WorkflowMockPlan.Mark(rawValue: String(word)).flatMap { line.hasPrefix("  ") ? $0 : nil }
    }
}
