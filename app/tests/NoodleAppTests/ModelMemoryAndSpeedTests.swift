import Foundation
import Testing
@testable import NoodleApp
import NoodleModels

@MainActor @Suite struct ModelMemoryAndSpeedTests {
    @Test func onlyATransientShortfallCountsAsMemory() {
        let short = #"{"error":"Not enough GPU memory: 9.0 GB needed, 3.0 GB is available"}"#
        #expect(ModelMemoryRefusal.matches(status: 400, body: short))
        #expect(!ModelMemoryRefusal.matches(status: 400, body: "context too long"))
        #expect(!ModelMemoryRefusal.matches(status: 500, body: short))
        // A prompt that cannot fit even with the cache freed is a long conversation, not a busy Mac.
        #expect(!ModelMemoryRefusal.matches(status: 400, body: "GPU memory: prompt needs 9 GB, 3 GB is available even after freeing the prefix cache"))
        #expect(ModelMemoryRefusal.matchesMidStream("The model ran out of GPU memory while writing"))
        #expect(!ModelMemoryRefusal.matchesMidStream("The model ran out of memory."))
    }

    @Test func midStreamOutOfMemoryIsFriendlyAndNeverRetried() async throws {
        var decoder = ModelPromptDecoder()
        let event = "event: error\ndata: {\"error\":{\"message\":\"generation ran out of GPU memory\"}}\n\n"
        do {
            for byte in event.utf8 { _ = try decoder.consume(byte) }
            Issue.record("should have thrown")
        } catch let refusal as ModelMemoryRefusal { #expect(!refusal.transient) }
        var calls = 0
        try? await ModelMemoryRefusal.retrying(delay: .zero, onWait: { _ in }, { calls += 1; throw ModelMemoryRefusal(transient: false) })
        #expect(calls == 1)
    }

    @Test func refusalRetriesThreeTimesThenFails() async {
        var calls = 0
        var waits = 0
        do {
            try await ModelMemoryRefusal.retrying(delay: .zero, onWait: { if $0 { waits += 1 } }, {
                calls += 1
                throw ModelMemoryRefusal()
            })
            Issue.record("should have thrown")
        } catch { #expect(error is ModelMemoryRefusal) }
        #expect(calls == 4 && waits == 3)
        calls = 0
        try? await ModelMemoryRefusal.retrying(delay: .zero, onWait: { _ in }, {
            calls += 1
            if calls < 3 { throw ModelMemoryRefusal() }
        })
        #expect(calls == 3)
    }

    @Test func aContextThatDoesNotFitIsRecognised() {
        let body = #"{"error":{"message":"Model load failed: SessionCreateFailed","type":"model_load_failed"}}"#
        #expect(ModelMemoryRefusal.matches(status: 500, body: body) && ModelMemoryRefusal.matchesContext(status: 500, body: body))
        #expect(!ModelMemoryRefusal.matches(status: 500, body: "Model load failed: FileNotFound"))
    }

    @Test func theChatSaysItsContextIsSmallerAndPassesOnAChosenSize() async throws {
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), assistantStore: ModelAssistantStore())
        let ran = CommandLog()
        store.runCommand = { arguments, _ in
            ran.add(arguments)
            return arguments.contains("status")
                ? CLI.Result(code: 0, output: #"{"phase":"ready","model":"m","contextTokens":16384,"fullContextTokens":32768}"#)
                : CLI.Result(code: 0, output: arguments.contains("catalog") ? "[]" : "")
        }
        await store.pollStatus { LocalModelStatus(phase: .ready, model: "m", contextTokens: 32768) }
        #expect(ModelContextNote.text(store.status) == nil)
        #expect(await store.useSmallerContext())
        #expect(ran.all.first == ["model", "_smaller-context", "m"])
        let note = try #require(ModelContextNote.text(store.status))
        #expect(note.contains(16384.formatted()) && note.contains(32768.formatted()))

        _ = store.chat.appendUser("hi", modelID: "m")
        store.chat.configure(assistantID: nil, settings: .init(contextLength: 20_000))
        ran.clear()
        _ = await store.useSmallerContext()
        #expect(ran.all.first == ["model", "_smaller-context", "m", "--min-context", "20000"])
        await store.perform(.start("m"))
        #expect(ran.all.contains(["model", "serve", "m", "--min-context", "20000"]))
        store.runCommand = { _, _ in CLI.Result(code: 1, output: "noodle: the context stays at 32768 tokens, because 20000 were asked for") }
        #expect(await store.useSmallerContext() == false)
    }

    @Test func aChatThatKeepsMoreHistoryLoadsTheFullContextAgainAndOnlyForItsOwnModel() async throws {
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), assistantStore: ModelAssistantStore())
        let ran = CommandLog()
        store.runCommand = { arguments, _ in
            ran.add(arguments)
            return CLI.Result(code: 0, output: arguments.contains("status") ? #"{"phase":"ready","model":"m","contextTokens":32768}"# : "")
        }
        await store.pollStatus { LocalModelStatus(phase: .ready, model: "m", contextTokens: 8192, fullContextTokens: 32768) }
        _ = store.chat.appendUser("hi", modelID: "m")
        store.chat.configure(assistantID: nil, settings: .init(contextLength: 8000))
        try await store.restoreChosenContext()
        #expect(ran.all.isEmpty, "8192 already holds it")
        store.chat.configure(assistantID: nil, settings: .init(contextLength: 20_000))
        try await store.restoreChosenContext()
        #expect(ran.all.first == ["model", "serve", "m", "--min-context", "20000"])
        #expect(store.status.contextTokens == 32768 && store.status.fullContextTokens == nil)
        #expect(store.chosenContextArguments(for: "another") == [])
    }

    @Test func cancellingTheWaitStopsRetrying() async {
        var calls = 0
        let task = Task { @MainActor in
            try await ModelMemoryRefusal.retrying(delay: .seconds(30), onWait: { _ in }, { calls += 1; throw ModelMemoryRefusal() })
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.result
        #expect(calls == 1)
        if case .success = result { Issue.record("cancelled wait must throw") }
    }

    @Test func refusalShowsPlainProblemWithRetry() async {
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), assistantStore: ModelAssistantStore())
        await store.runPrompt("hi", modelID: "m") { _, _, _ in throw ModelMemoryRefusal() }
        #expect(store.memoryRefused && store.problem == nil)
        store.dismissMemoryRefusal()
        #expect(!store.memoryRefused)
        // Another failure that happens to share the text is not a refusal.
        await store.runPrompt("hi", modelID: "m") { _, _, _ in throw ModelPromptError(ModelMemoryRefusal.title) }
        #expect(!store.memoryRefused && store.problem != nil)
    }

    @Test func tryAgainAfterAModelSwitchKeepsTheOldMessage() async {
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), assistantStore: ModelAssistantStore())
        store.runCommand = { _, _ in CLI.Result(code: 1, output: "noodle: no runner") }
        await store.runPrompt("hello there", modelID: "a") { _, _, _ in throw ModelMemoryRefusal() }
        await store.pollStatus { LocalModelStatus(phase: .ready, model: "b") }
        await store.retryLastMessage()
        let texts = store.chat.conversations.flatMap(\.messages).filter { $0.role == .user }.map(\.content)
        #expect(texts.filter { $0 == "hello there" }.count == 2)
        #expect(store.chat.conversations.contains { $0.modelID == "a" && $0.messages.contains { $0.content == "hello there" } })
    }

    @Test func thinkingIsOffUnlessAsked() throws {
        let endpoint = LocalModelEndpoint(model: "m", baseURL: URL(string: "http://127.0.0.1:1/v1")!, apiKey: "k")
        func thinking(_ settings: ModelChatSettings) throws -> Bool? {
            let data = try #require(ModelPromptStream.request(messages: [.init(role: .user, content: "x")], to: endpoint, settings: settings).httpBody)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["enable_thinking"] as? Bool
        }
        #expect(try thinking(.init()) == false)
        #expect(try thinking(.init(thinking: true)) == true)
        #expect(ModelChatSettings().isDefault)
    }

    @Test func cachedTokensAndSpeedLine() throws {
        var decoder = ModelPromptDecoder()
        let event = #"data: {"choices":[],"usage":{"completion_tokens":40,"prompt_tokens":20,"prompt_tokens_details":{"cached_tokens":12}}}"# + "\n\ndata: [DONE]\n\n"
        for byte in event.utf8 { _ = try decoder.consume(byte) }
        #expect(decoder.cachedTokens == 12 && decoder.promptTokens == 20)
        let metrics = ModelGenerationMetrics(timeToFirstToken: 0.3, elapsed: 2.3, outputTokens: 40, cachedTokens: 12, promptTokens: 20)
        #expect(metrics.speedLine == "15 words/s · 0.3 s to first word · from cache")
        // Reusing a sliver of the prompt is not worth saying.
        let sliver = ModelGenerationMetrics(timeToFirstToken: 0.3, elapsed: 2.3, outputTokens: 40, cachedTokens: 3, promptTokens: 20)
        #expect(sliver.speedLine?.contains("from cache") == false)
        #expect(ModelGenerationMetrics(elapsed: 1).speedLine == nil)
    }

    @Test func preferredModelIsGemmaE4BFrom16GB() {
        #expect(ModelLibraryPolicy.preferredModelID(totalMemory: 8 << 30) == "qwen3.5-2b")
        for gib: UInt64 in [16, 32] { #expect(ModelLibraryPolicy.preferredModelID(totalMemory: gib << 30) == "gemma4-e4b") }
    }

    @Test func recommendsThePinnedModelElseSmallestThatFits() {
        let small = LocalModel(id: "small", name: "S", bytes: 1 << 30, installed: false, downloadable: true)
        let huge = LocalModel(id: "huge", name: "H", bytes: 100 << 30, installed: false, downloadable: true)
        let memory: UInt64 = 16 << 30
        #expect(ModelLibraryPolicy.recommended([huge, small], totalMemory: memory)?.id == "small")
        let pinned = LocalModel(id: ModelLibraryPolicy.preferredModelID(totalMemory: memory), name: "P", bytes: 2 << 30, installed: false, downloadable: true)
        #expect(ModelLibraryPolicy.recommended([small, pinned], totalMemory: memory)?.id == pinned.id)
        let installed = LocalModel(id: "have", name: "I", bytes: 1, installed: true, downloadable: true)
        #expect(ModelLibraryPolicy.recommended([installed, pinned], totalMemory: memory) == nil)
    }

    @Test func installedModelsNeverReadTooBig() {
        let big = LocalModel(id: "big", name: "B", bytes: 100 << 30, installed: false, downloadable: true)
        #expect(ModelLibraryPolicy.fit(big, totalMemory: 16 << 30) == .tooBig)
        let have = LocalModel(id: "big", name: "B", bytes: 100 << 30, installed: true, downloadable: true)
        #expect(ModelLibraryPolicy.fit(have, totalMemory: 16 << 30) == .tight)
    }

    @Test func claudeCodeGetsTheServerRootAndKey() {
        let url = URL(string: "http://127.0.0.1:11345/v1")!
        let claude = ModelConnectApp.claudeCode.snippet(baseURL: url, key: "K", model: "m")
        #expect(claude.contains("ANTHROPIC_BASE_URL=http://127.0.0.1:11345\n") && claude.contains("=K"))
        #expect(claude.contains("ANTHROPIC_DEFAULT_HAIKU_MODEL=m\n") && claude.contains("ANTHROPIC_SMALL_FAST_MODEL=m\n"))
        for app in ModelConnectApp.allCases where app != .claudeCode {
            #expect(app.snippet(baseURL: url, key: "K", model: "m").contains("http://127.0.0.1:11345/v1"))
        }
    }

    @Test func loadRefusalReasonIsParsedAndCarriedToModelsPage() async throws {
        let curlAndJSON = """
        curl: (22) The requested URL returned error: 503
        {"error":{"message":"Not enough free memory to load model","type":"out_of_memory","param":null,"code":503}}
        """
        #expect(LocalModelMemoryRefusal.reason(in: curlAndJSON) == "Not enough free memory to load model")
        #expect(LocalModelMemoryRefusal.reason(in: #"{"error": {"message": "Need 18 GB, 12 GB free", "type": "out_of_memory"}}"#) == "Need 18 GB, 12 GB free")
        #expect(LocalModelMemoryRefusal.reason(in: #"{"error":{"message":"bad request","type":"invalid_request_error"}}"#) == nil)
        #expect(ModelMemoryRefusal.matches(status: 503, body: curlAndJSON))
        #expect(!ModelMemoryRefusal.matches(status: 503, body: "Service Unavailable"))

        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), assistantStore: ModelAssistantStore())
        store.runCommand = { arguments, _ in
            if arguments == ["model", "serve", "m"] {
                return CLI.Result(code: 1, output: "noodle: \(LocalModelMemoryRefusal.message)\nNot enough free memory to load model")
            }
            if arguments == ["model", "catalog", "--json"] { return CLI.Result(code: 0, output: "[]") }
            if arguments == ["model", "status", "--json"] { return CLI.Result(code: 0, output: #"{"phase":"stopped"}"#) }
            return CLI.Result(code: 0, output: "")
        }
        await store.perform(.start("m"))
        let problem = try #require(store.problem)
        #expect(problem.title == "Couldn’t start the model")
        #expect(problem.detail.contains("Not enough free memory to load model"))
        #expect(problem.retry == .start("m"))

        await store.runPrompt("hi", modelID: "m") { _, _, _ in
            throw ModelMemoryRefusal(reason: LocalModelMemoryRefusal.reason(in: curlAndJSON))
        }
        #expect(store.memoryRefused)
        #expect(store.memoryRefusalReason == "Not enough free memory to load model")
        store.dismissMemoryRefusal()
        #expect(!store.memoryRefused && store.memoryRefusalReason == nil)
    }
}

/// The commands a store ran, from whichever thread ran them.
private final class CommandLog: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [[String]] = []
    var all: [[String]] { lock.withLock { commands } }
    func add(_ arguments: [String]) { lock.withLock { commands.append(arguments) } }
    func clear() { lock.withLock { commands = [] } }
}
