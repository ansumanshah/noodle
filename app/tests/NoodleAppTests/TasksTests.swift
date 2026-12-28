import Foundation
import NoodleAgent
import NoodleModels
import SwiftUI
import Testing
@testable import NoodleApp

@MainActor @Suite struct TasksTests {
    private func home() throws -> URL {
        let home = testFolder.resolvingSymlinksInPath().appendingPathComponent("tasks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("project"), withIntermediateDirectories: true)
        return home
    }
    private final class Seen: @unchecked Sendable { let lock = NSLock(); var arguments: [String] = [], environment: [String: String] = [:] }
    private static let key = "sk-ant-test-0123456789abcdef"

    @Test func aTaskRunsWithItsLimitsAndTheKeyIsNeverAnArgument() async throws {
        let home = try home(), seen = Seen(), id = "20261225-101500-a1b2"
        defer { try? FileManager.default.removeItem(at: home) }
        let records = AgentRunStore(noodleRoot: home)
        let store = TasksStore(root: home, command: .init(run: { arguments, environment, line in
            seen.lock.withLock { (seen.arguments, seen.environment) = (arguments, environment) }
            try? records.create(id)
            var meta = await TasksDemo.task(id, "x", .running, spent: 0)
            try? records.save(meta)
            line(#"{"event":"status","text":"run 20261225-101500-a1b2: copying /p"}"#)
            line(#"{"event":"text","text":"working\u001b[31m"}"#)
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            meta.status = .cancelled
            try? records.save(meta)
            return .init(code: 1, output: "")
        }, sandboxes: { [.claude, .codex] }), secrets: .memory())
        #expect(throws: (any Error).self) { try store.saveKey("short") }
        #expect(!store.keys.contains(.claude))
        try store.saveKey(Self.key + "\n")
        store.start(TaskDraft(folder: "/p", task: "Fix it", budget: 2, minutes: 10))
        try await reached { store.log.count >= 2 && !store.tasks.isEmpty }
        #expect(store.current == id && store.log.last == "working[31m")
        #expect(store.tasks.first.map(store.isRunning) == true)
        store.stop()
        try await reached { store.work == nil && store.tasks.first?.status == .cancelled }
        #expect(store.problem == nil)
        #expect(seen.arguments.prefix(3) == ["agent", "run", "/p"] && seen.arguments.contains("2.00") && seen.arguments.contains("10m"))
        #expect(!seen.arguments.joined().contains(Self.key) && seen.environment["ANTHROPIC_API_KEY"] == Self.key)
        store.forgetKey()
        #expect(!store.keys.contains(.claude))
    }

    @Test func aTaskOnAModelOfThisMacNeedsNoKeyAndNoBudget() async throws {
        let home = try home(), seen = Seen()
        defer { try? FileManager.default.removeItem(at: home) }
        var other = LocalModel(id: "theirs", name: "Theirs", bytes: 1, installed: true, downloadable: false)
        other.source = "LM Studio"
        let models = [LocalModel(id: "qwen3.5-4b", name: "Qwen 3.5 4B", bytes: 1, installed: true, downloadable: true, backend: .mlx), other,
                      LocalModel(id: "big", name: "Big", bytes: 1, installed: false, downloadable: true),
                      LocalModel(id: "ears", name: "Ears", bytes: 1, installed: true, downloadable: true, kind: .speechToText)]
        let store = TasksStore(root: home, command: .init(run: { arguments, environment, _ in
            seen.lock.withLock { (seen.arguments, seen.environment) = (arguments, environment) }
            return .init(code: 1, output: "noodle: the model could not start: not enough memory")
        }, sandboxes: { [.claude, .codex] }, models: { models }), secrets: .memory())
        await store.loadModels()
        #expect(store.localModels?.map(\.id) == ["qwen3.5-4b"])
        store.start(TaskDraft(folder: "/p", task: "Fix it", model: "qwen3.5-4b", minutes: 60))
        try await reached { store.work == nil }
        #expect(seen.arguments == ["agent", "run", "/p", "--task", "Fix it", "--local", "qwen3.5-4b", "--timeout", "60m", "--json"])
        #expect(seen.environment.isEmpty && store.problem == "the model could not start: not enough memory")
    }

    @Test func aTaskThatCannotStartSaysWhy() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = TasksStore(root: home, command: .init(run: { _, _, _ in .init(code: 1, output: "noodle: the engine is not running") }, sandboxes: { nil }), secrets: .memory())
        // No key: the command never runs, or it would look for another key and spend that.
        store.start(TaskDraft(folder: "/p", task: "x"))
        #expect(store.work == nil && store.problem?.contains("Keychain") == true)
        try store.saveKey(Self.key)
        store.start(TaskDraft(folder: "/p", task: "x"))
        try await reached { store.work == nil }
        #expect(store.problem == "the engine is not running" && store.hasSandbox == nil)
    }

    /// The engine gives a cancelled job no answer; the page once took that for "set up".
    @Test func stoppingTheSetupLeavesItToDo() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = TasksStore(root: home, command: .init(run: { _, _, line in
            line("building")
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            return .init(code: 130, output: "")
        }, sandboxes: { Task.isCancelled ? nil : [] }), secrets: .memory())
        store.setUp()
        try await reached { !store.log.isEmpty }
        // To its very end: the refresh after the work is done asked in the stopped job, and forgot the answer.
        let job = store.job
        store.stop()
        await job?.value
        #expect(store.work == nil)
        #expect(store.hasSandbox == false && store.problem == nil)
    }

    @Test func leavingThePageWhileItAsksKeepsWhatIsKnown() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = TasksStore(root: home, command: .init(run: { _, _, _ in .init(code: 0, output: "") },
                                                          sandboxes: { Task.isCancelled ? nil : [] }), secrets: .memory())
        let page = Task { await store.refresh() }
        page.cancel()
        await page.value
        #expect(store.hasSandbox == false)
    }

    @Test func aTaskThatDidNotStartKeepsWhatWasWritten() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let draft = TaskDraft(folder: "/p", task: "Fix it", model: "qwen3.5-4b")
        let store = TasksStore(root: home, command: .init(run: { _, _, _ in .init(code: 1, output: "noodle: image x is missing; run `noodle agent build` first") },
                                                          sandboxes: { [] }), secrets: .memory())
        store.start(draft)
        try await reached { store.work == nil }
        #expect(store.unstarted == draft && store.problem?.contains("Press Set Up") == true && store.problem?.contains("noodle agent") == false)
    }

    @Test func aTaskCanBeTriedAgainWithItsOwnLimits() {
        var task = TasksDemo.task("20261225-101500-a1b2", "Fix it", .cancelled, spent: 0)
        (task.model, task.budgetUSD, task.timeoutSeconds) = ("claude-opus-5-6", 5, 2400)
        let same = TaskDraft(again: task)
        #expect(same.task == task.task && same.folder == task.folder && same.budget == 5 && same.minutes == 40)
        (task.model, task.budgetUSD, task.timeoutSeconds) = ("qwen3.5-4b", 0.33, 95)
        #expect(TaskDraft(again: task).model == AgentSandbox.defaultModel)   // a Claude model that is gone, not a local one
        task.local = true
        let fitted = TaskDraft(again: task)
        #expect(fitted.isLocal && fitted.budget == 1 && fitted.minutes == 60)
    }

    @Test func aModelErrorIsShownWithoutTheSandboxAdvice() {
        let said = "API Error: 500 Not enough memory. This is a server-side issue, usually temporary. Check your inference gateway (proxy:8080)."
        #expect(TaskDraft.explained(said) == "The model answered with an error: Not enough memory.")
        #expect(TaskDraft.explained("I fixed it. API Error: 500 x") == "I fixed it. API Error: 500 x")
    }

    @Test func aDiffColoursOnlyItsAddedAndRemovedLines() {
        let shown = TaskLog.coloured("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same")
        func colour(_ line: String) -> Color? { shown.range(of: line).flatMap { shown[$0].foregroundColor } }
        func behind(_ line: String) -> Color? { shown.range(of: line).flatMap { shown[$0].backgroundColor } }
        #expect(String(shown.characters).hasSuffix("-old\n+new\n same"))
        #expect(behind("-old") == Status.error.opacity(0.18) && behind("+new") == Status.running.opacity(0.18) && behind(" same") == nil)
        #expect(colour("--- a/x") == .secondary && colour("+++ b/x") == .secondary)
    }

    @Test func anInterruptedTaskIsNotShownAsRunning() async throws {
        let home = try home(), records = AgentRunStore(noodleRoot: home), id = "20261225-101500-a1b2"
        defer { try? FileManager.default.removeItem(at: home) }
        try records.create(id)
        try records.save(TasksDemo.task(id, "x", .running, spent: 0))
        var older = TasksDemo.task("20261224-101500-a1b2", "older", .running, spent: 0)
        older.startedAt = older.startedAt.addingTimeInterval(-86_400)
        try records.create(older.id)
        try records.save(older)
        let store = TasksStore(root: home, command: .init(run: { _, _, _ in .init(code: 0, output: "") }, sandboxes: { [.claude, .codex] }), secrets: .memory())
        // Another process runs it: the lock is held.
        let lock = try records.lock()
        await store.refresh()
        #expect(store.tasks.map(store.isRunning) == [true, false] && store.isBusyElsewhere)
        lock.release()
        await store.refresh()
        #expect(store.tasks.first.map(store.isRunning) == false && !store.isBusyElsewhere)
    }

    @Test func applyChangesTheFolderOnceAndAllowedSitesLeaveTheList() async throws {
        let home = try home(), project = home.appendingPathComponent("project"), records = AgentRunStore(noodleRoot: home), id = "20261225-101500-a1b2"
        defer { try? FileManager.default.removeItem(at: home) }
        try "one\n".write(to: project.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        var meta = TasksDemo.task(id, "x", .succeeded, spent: 0.1, files: ["a.txt"], blocked: ["example.com:443", "10.0.0.1:22"])
        meta.folder = project.path
        try records.create(id)
        try records.save(meta)
        try "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-one\n+two\n".write(to: records.patchFile(id), atomically: true, encoding: .utf8)
        let store = TasksStore(root: home, command: .init(run: { _, _, _ in .init(code: 0, output: "") }, sandboxes: { [.claude, .codex] }), secrets: .memory())
        await store.refresh()
        #expect(store.refused(meta) == ["example.com"])
        store.allow("example.com", for: meta)
        #expect(store.refused(meta).isEmpty)
        let changes = try #require(await store.changes(id))
        #expect(changes.findings.isEmpty && !changes.isCut)
        await store.apply(changes, of: id)
        #expect(try String(contentsOf: project.appendingPathComponent("a.txt"), encoding: .utf8) == "two\n")
        #expect(store.tasks.first?.status == .applied && store.problem == nil)
        await store.undo(id)
        #expect(try String(contentsOf: project.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
        #expect(store.tasks.first?.status == .succeeded && store.problem == nil)
        await store.undo(id)
        #expect(store.problem != nil)
        await store.remove(id)
        #expect(store.tasks.isEmpty && store.problem == nil)
    }

    @Test func pagesRender() async {
        func shot(_ name: String, _ size: CGSize, _ view: some View) async {
            _ = await RenderHarness.render(view.environment(\.productTone, Route.tasks.tone).buttonStyle(.neutralAction)
                .frame(width: size.width, height: size.height), name: name, size: size)
        }
        await shot("models-tasks", CGSize(width: 920, height: 760), TasksPage(store: TasksDemo.store))
        let empty = TasksStore(root: testFolder.appendingPathComponent("none"), secrets: .memory(), demo: true)
        empty.sandboxes = []
        await shot("models-tasks-setup", CGSize(width: 920, height: 520), TasksPage(store: empty))
        ViewText(TasksPage(store: empty), "setup").expect(shows: ["Set up Tasks", "about 400 MB", "Set Up"])
        await shot("models-tasks-new", CGSize(width: 560, height: 560), TaskSheet(store: TasksDemo.store, started: {}))
        ViewText(TaskSheet(store: TasksDemo.store, started: {}), "new").expect(shows: ["New Task", "No folder chosen", "Spend up to", "Stop after"])
        let local = TaskSheet(store: TasksDemo.store, started: {}, draft: TaskDraft(folder: "/Users/me/shop", task: "Fix the failing checkout test", model: "qwen3.5-4b", minutes: 60))
        await shot("models-tasks-new-local", CGSize(width: 560, height: 560), local)
        ViewText(local, "local").expect(shows: ["On This Mac", "nothing goes to Anthropic"], hides: ["Spend up to", "Forget Key"])
        ViewText(TasksPage(store: TasksDemo.store), "tasks").expect(shows: ["Fix the failing checkout test", "Ready to review", "fonts.example.com", "Allow for This Folder", "1 file changed", "Apply to shop"])
        #expect(TaskDraft.name("claude-opus-5-6") == "Opus 5.6")
    }
}
