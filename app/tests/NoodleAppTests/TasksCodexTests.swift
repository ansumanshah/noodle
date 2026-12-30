import Foundation
import NoodleAgent
import SwiftUI
import Synchronization
import Testing
@testable import NoodleApp

/// An OpenAI model in New Task: Codex runs it, with its own key and its own setup.
@MainActor @Suite struct TasksCodexTests {
    private static let anthropic = "sk-ant-test-0123456789abcdefghij", openAI = "sk-proj-test-0123456789abcdefghij"
    private let draft = TaskDraft(folder: "/p", task: "Fix it", model: "gpt-6.2-sol", budget: 2, minutes: 10)

    private final class Calls: Sendable {
        private let all = Mutex<[(arguments: [String], environment: [String: String])]>([])
        func add(_ arguments: [String], _ environment: [String: String]) { all.withLock { $0.append((arguments, environment)) } }
        var last: (arguments: [String], environment: [String: String])? { all.withLock { $0.last } }
    }

    private func store(_ calls: Calls, code: Int32 = 0, ready: @escaping @Sendable () -> Set<AgentProgram>? = { [.claude, .codex] }) -> TasksStore {
        TasksStore(root: testFolder.appendingPathComponent("codex-\(UUID().uuidString)"), command: .init(run: { arguments, environment, _ in
            calls.add(arguments, environment)
            return .init(code: code, output: code == 0 ? "" : "noodle: image x is missing")
        }, sandboxes: { ready() }), secrets: .memory())
    }

    @Test func eachCompanyGetsOnlyItsOwnKey() async throws {
        let calls = Calls(), store = store(calls)
        try store.saveKey(Self.anthropic)
        // An Anthropic key does not stand in for the missing one.
        store.start(draft)
        #expect(store.work == nil && calls.last == nil && store.problem?.contains("OpenAI") == true)
        #expect(throws: TaskKeyError.self) { try store.saveKey(Self.anthropic, for: .codex) }
        #expect(throws: TaskKeyError.self) { try store.saveKey(Self.openAI) }
        try store.saveKey(Self.openAI, for: .codex)
        store.start(draft)
        try await reached { store.work == nil }
        #expect(calls.last?.arguments == ["agent", "run", "/p", "--task", "Fix it", "--model", "gpt-6.2-sol", "--budget", "2.00", "--timeout", "10m", "--json"])
        #expect(calls.last?.environment == ["OPENAI_API_KEY": Self.openAI, "NOODLE_AGENT_KEY_COMMAND": ""])
        store.forgetKey(for: .codex)
        #expect(store.keys == [.claude])
    }

    @Test func settingUpCodexKeepsWhatWasWritten() async throws {
        let calls = Calls(), store = store(calls, ready: { calls.last == nil ? [.claude] : [.claude, .codex] })
        await store.refresh()
        store.setUp(.codex, keeping: draft)
        #expect(store.settingUp == .codex && store.draftAfterSetup == nil)
        try await reached { store.work == nil }
        #expect(calls.last?.arguments == ["agent", "build", "--codex"] && calls.last?.environment.isEmpty == true)
        #expect(store.nextDraft == draft && store.draftAfterSetup == draft)
    }

    @Test func aSetupThatFailedDoesNotOpenTheSheetAgain() async throws {
        let store = store(Calls(), code: 1, ready: { [.claude] })
        store.setUp(.codex, keeping: draft)
        try await reached { store.work == nil }
        #expect(store.draftAfterSetup == nil && store.nextDraft == draft && store.problem != nil)
    }

    @Test func itsOwnSitesAreNotOffered() {
        var task = TasksDemo.task("20261225-101500-a1b2", "x", .succeeded, spent: 0, blocked: ["chatgpt.com:443", "example.com:443"])
        task.model = "gpt-6.2-sol"
        #expect(store(Calls()).refused(task) == ["example.com"])
    }

    @Test func aMissingCodexIsNamed() async throws {
        let store = store(Calls(), code: 1, ready: { [.claude] })
        try store.saveKey(Self.openAI, for: .codex)
        store.start(draft)
        try await reached { store.work == nil }
        #expect(store.problem?.hasPrefix("Codex has to be set up first") == true && store.unstarted == draft)
    }

    @Test func newTaskStartsWithAnAgentThatIsThere() async {
        let store = store(Calls(), ready: { [.codex] })
        await store.refresh()
        #expect(store.hasSandbox == true && store.nextDraft.agent == .codex)
        // An update brought a new Claude Code: its user is not moved to OpenAI.
        store.tasks = [TasksDemo.task("20261225-101500-a1b2", "x", .succeeded, spent: 0)]
        #expect(store.nextDraft.agent == .claude)
    }

    @Test func theSheetSaysWhoGetsTheCode() async {
        let size = CGSize(width: 560, height: 560)
        func shot(_ name: String, _ store: TasksStore) async -> ViewText {
            let sheet = TaskSheet(store: store, started: {}, draft: draft)
            _ = await RenderHarness.render(sheet.environment(\.productTone, Route.tasks.tone).buttonStyle(.neutralAction).frame(width: size.width, height: size.height), name: name, size: size)
            return ViewText(sheet, name)
        }
        await shot("models-tasks-new-codex-setup", TasksDemo.store).expect(shows: ["Codex is not set up yet", "Set Up Codex", "sends what it reads to OpenAI"], hides: ["Start", "API key"])
        let ready = TasksStore(root: testFolder.appendingPathComponent("none"), secrets: .memory(), demo: true)
        ready.sandboxes = [.claude, .codex]
        await shot("models-tasks-new-codex", ready).expect(shows: ["OpenAI API key", "Start", "Keychain to pay for API calls"], hides: ["Set Up", "Anthropic"])
        #expect(TaskDraft.name("gpt-6.2-sol") == "GPT-6.2 Sol" && TaskDraft.name("gpt-6-luna") == "GPT-6 Luna")
    }
}
