import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

@MainActor @Suite struct ModelComparisonTests {
    private actor Runner {
        var commands: [[String]] = []
        var current: String?
        let session = UUID().uuidString
        let models: [LocalModel]
        let fail: Bool

        init(_ models: [LocalModel], fail: Bool) { self.models = models; self.fail = fail }

        func run(_ args: [String]) throws -> CLI.Result {
            commands.append(args)
            let encoder = JSONEncoder()
            let data: Data
            switch args[1] {
            case "catalog": data = try encoder.encode(models)
            case "status":
                data = try encoder.encode(LocalModelStatus(phase: current == nil ? .stopped : .ready,
                                                           model: current, residentBytes: 998))
            case "endpoint":
                let id = try #require(current)
                data = try encoder.encode(LocalModelEndpoint(model: MLXServeLaunch.modelID(id),
                                                            baseURL: URL(string: "http://127.0.0.1:11345/v1")!, apiKey: "fixture"))
            case "_compare-start", "serve":
                if fail { return .init(code: 1, output: "noodle: busy") }
                #expect(current == nil)
                current = args[2]
                return .init(code: 0, output: session)
            case "_compare-stop":
                #expect(current == args[2])
                #expect(session == args[3])
                current = nil
                return .init(code: 0, output: "")
            case "budget": return .init(code: 0, output: #"{"containerBytes":0}"#)
            default: Issue.record("Unexpected helper command"); return .init(code: 1, output: "")
            }
            return .init(code: 0, output: String(decoding: data, as: UTF8.self))
        }
    }

    private func makeStore(fail: Bool = false) async -> (ModelsPageStore, Runner) {
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory())
        let runner = Runner([ModelRecommendationTests.liquid, ModelRecommendationTests.small], fail: fail)
        store.runCommand = { args, _ in (try? await runner.run(args)) ?? .init(code: 1, output: "Invalid test command") }
        await store.refresh()
        return (store, runner)
    }

    @Test func samePromptOneAtATimeWithoutHistory() async throws {
        let (store, runner) = await makeStore()
        var replies: [ModelTrial] = []
        let pair = store.models.map(\.id)
        try await store.compare(pair, prompt: "  question  ", request: { prompt, endpoint in
            #expect(prompt == "question")
            #expect(store.busy)
            return ModelTrial(answer: endpoint.model)
        }, update: { _, result in if let result { replies.append(result) } })
        #expect(replies.map(\.answer) == pair.map(MLXServeLaunch.modelID))
        #expect(replies.map(\.memory) == [998, 998])
        #expect(store.chat.conversations.isEmpty)
        #expect(!store.busy)
        #expect(await runner.current == nil)
        let lifecycle = await runner.commands.map { $0[1] }.filter { $0.hasPrefix("_compare") }
        #expect(lifecycle == ["_compare-start", "_compare-stop", "_compare-start", "_compare-stop"])
    }

    @Test func cancellationReleasesOnlyTheFirstSession() async throws {
        let (store, runner) = await makeStore()
        let task = Task {
            try await store.compare(store.models.map(\.id), prompt: "question", request: { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
                return ModelTrial(answer: "")
            }, update: { _, _ in })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!store.busy)
        #expect(await runner.current == nil)
        #expect(await runner.commands.filter { $0[1] == "_compare-start" }.count == 1)
    }

    @Test(arguments: [false, true]) func applyOnlyChangesChatOnSuccess(fail: Bool) async throws {
        let (store, runner) = await makeStore(fail: fail)
        let original = store.chat.appendUser("existing", modelID: "another")
        let plan = try #require(ModelRecommendation.pick(store.models, goal: .memory, memory: .init(total: 16 << 30, containers: 0),
                                                         benchmarks: .init(), speeds: .init(home: nil)))
        let success = await store.apply(plan)
        #expect(success == !fail)
        #expect(store.chat.conversations.first(where: { $0.id == original })?.messages.first?.content == "existing")
        #expect(store.chat.current?.settings == (fail ? nil : plan.settings))
        #expect(store.selectedModelID == (fail ? nil : plan.model.id))
        #expect(await runner.commands.contains(["model", "serve", plan.model.id, "--min-context", "4096"]))
        #expect(!store.busy)
    }
}
