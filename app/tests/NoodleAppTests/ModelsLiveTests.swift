import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

@MainActor struct ModelsLiveTests {
    /// Opt-in, using two preinstalled packs and an isolated server home.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_COMPARE_CLI"] != nil))
    func compareInstalled() async throws {
        let environment = ProcessInfo.processInfo.environment
        let cli = URL(fileURLWithPath: try #require(environment["NOODLE_COMPARE_CLI"]))
        let home = URL(fileURLWithPath: try #require(environment["NOODLE_HOME"])).resolvingSymlinksInPath()
        let tempRoot = URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath()
        try #require(home.deletingLastPathComponent().path == tempRoot.path)
        try #require(home.lastPathComponent.hasPrefix("noodle-compare."))
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory())
        store.runCommand = { args, timeout in await CLI.run(executable: cli, args, timeout: timeout) }
        await store.refresh()
        try #require(store.status.phase == .stopped)
        let pair = [ModelRecommendationTests.liquid.id, environment["NOODLE_COMPARE_SECOND"] ?? "hf.co/Nanbeige/Nanbeige4.3-3B-GGUF:Q4_K_M"]
        var replies = [ModelTrial]()
        try await store.compare(pair, prompt: "Write one line of Python to return the last item of a list named items.") { _, result in
            if let result {
                print("Local comparison sample", result.summary)
                replies.append(result)
            }
        }
        #expect(replies.count == 2)
        #expect(replies.allSatisfy { !$0.answer.isEmpty && $0.metrics != nil && $0.memory != nil })
        #expect(store.chat.conversations.isEmpty)
        try await store.reloadStatus()
        #expect(store.status.phase == .stopped)

        let plan = try #require(ModelRecommendation.pick(store.models.filter { $0.id == pair[0] }, goal: .memory,
                                                         memory: .init(total: ProcessInfo.processInfo.physicalMemory, containers: 0),
                                                         benchmarks: .init(), speeds: store.speeds))
        let ready = await store.apply(plan)
        try #require(ready, Comment(rawValue: store.problem?.detail ?? "The optimized chat did not start"))
        #expect(store.selectedModelID == pair[0])
        #expect(store.chat.current?.settings == plan.settings)
        await store.test("Write a Python expression for the sum of one and two.")
        #expect(store.problem == nil)
        #expect(!store.reply.isEmpty)
        await store.perform(.stop)
        #expect(store.status.phase == .stopped)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_MODELS_APP_CLI"] != nil))
    func manageAndPrompt() async throws {
        let environment = ProcessInfo.processInfo.environment
        let expectedCLI = URL(fileURLWithPath: try #require(environment["NOODLE_MODELS_APP_CLI"]))
        let cli = try #require(CLI.locate())
        try #require(cli.resolvingSymlinksInPath() == expectedCLI.resolvingSymlinksInPath())
        let home = URL(fileURLWithPath: try #require(environment["NOODLE_HOME"])).resolvingSymlinksInPath()
        let tempRoot = URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath()
        try #require(home.deletingLastPathComponent().path == tempRoot.path)
        try #require(home.lastPathComponent.hasPrefix("noodle-models-app."))
        let modelID = environment["NOODLE_MODELS_APP_MODEL"] ?? "gemma4"

        let store = ModelsPageStore(demo: false)
        await store.refresh()
        try #require(store.status.phase == .stopped)
        try #require(store.models.contains { $0.id == modelID && $0.downloadable })

        await store.perform(.download(modelID))
        try #require(store.problem == nil)
        try #require(store.models.contains { $0.id == modelID && $0.installed })

        await store.perform(.start(modelID))
        try #require(store.problem == nil)
        try #require(store.status.phase == .ready)
        #expect(store.status.model == modelID)
        let keyLength = await store.connectionKey()?.count
        #expect(keyLength == 64)

        await store.test("Say hello in one sentence.")
        #expect(store.problem == nil)
        #expect(!store.reply.isEmpty)
        #expect(store.response.state == .completed)
        #expect(store.activity == nil)

        let pending = Task { await store.test("Write a numbered list from 1 to 2000, with a short sentence for every number. Keep writing until the entire list is complete.") }
        defer { pending.cancel() }
        try await waitUntil { store.response.state == .receiving }
        try #require(store.response.state == .receiving)
        let partial = store.reply
        store.cancelPrompt()
        await pending.value
        #expect(store.response.state == .cancelled)
        #expect(store.reply.hasPrefix(partial))
        #expect(store.activity == nil)
        await store.refresh()
        try #require(store.status.phase == .ready)
        await store.test("Say hello again in one short sentence.")
        #expect(store.problem == nil)
        #expect(store.response.state == .completed)

        await store.perform(.stop)
        try #require(store.problem == nil)
        try #require(store.status.phase == .stopped)
        await store.perform(.remove(modelID))
        #expect(store.problem == nil)
        #expect(store.models.contains { $0.id == modelID && !$0.installed })

        await store.perform(.start(modelID))
        let problem = try #require(store.problem)
        #expect(problem.title == "Couldn’t start the model")
        #expect(problem.detail.contains("not installed"))
        #expect(problem.retry == .start(modelID))
        #expect(store.status.phase == .stopped)
        store.dismissProblem()
        #expect(store.problem == nil)
    }
}
