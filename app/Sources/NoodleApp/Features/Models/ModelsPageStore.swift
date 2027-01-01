import Foundation
import NoodleCore
import Observation
import NoodleModels

@MainActor @Observable
final class ModelsPageStore {
    /// The assistants sheet; the window toolbar's assistant menu opens it, the chat page presents it.
    var showsAssistants = false
    enum Activity: Equatable {
        case refresh, prompt, copyKey, comparing
        case command(Command)
    }

    struct Problem: Equatable {
        let title: String
        let detail: String
        var retry: Command?
    }

    enum DemoState: Equatable {
        case available, installed, downloading, verifying, starting, running, receiving, failed
        /// Nothing installed: the welcome card and library fit labels. `memoryShort`: the runner refused for memory.
        /// `runningPair`: `running` plus a second installed chat model, so the composer's model menu shows.
        case firstRun, memoryShort, runningPair
        case mlxRunning, mlxReceiving
        /// A finished reply that thought first.
        case thinking
        /// Streams until cancelled, then answers each new prompt with a short canned reply. For cancel checks.
        case streaming
    }

    private(set) var models: [LocalModel] = []
    private(set) var hasLoaded = false

    /// Renders and tests only: swaps in a catalog on a demo store.
    func showDemoCatalog(_ list: [LocalModel]) { if demo { models = list } }
    private(set) var status = LocalModelStatus(phase: .stopped)
    /// The runner's memory, kept apart from `status`: it moves every poll, and status equality ignores it.
    private(set) var residentBytes: UInt64?
    /// Memory running containers keep, for the library's fit labels; 0 until the library asks.
    var containerBytes: UInt64 = 0

    func loadContainerMemory() async {
        guard !demo else { return }
        let result = await runCommand(["memory", "budget", "--json"], 30)
        let object = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8))) as? [String: Any]
        containerBytes = (object?["containerBytes"] as? NSNumber)?.uint64Value ?? 0
    }

    var activity: Activity?
    /// The load stage read while Start runs; an outside start shows in `status`.
    var polledLoad: LocalModelLoad?
    var load: LocalModelLoad? { polledLoad ?? status.load }
    /// Decode speeds measured on this Mac.
    var speeds: ModelSpeeds
    var downloadProgress: LocalModelPullProgress?
    var cancellingDownload = false
    var problem: Problem?
    let response = ModelPromptResponse()
    /// Tool calls of the reply in progress, the pending write approval and undo.
    let tools = ModelToolSession()
    let agent: ChatAgentSession
    let chat: ModelChatHistory
    let assistants: ModelAssistantStore
    /// Folders attached for search, with their indexes.
    let folders: ModelFolderStore
    var generationMetrics: ModelGenerationMetrics?
    var waitingForMemory = false
    /// The last send was refused for memory; the prompt panel shows a note with Try Again.
    var memoryRefused = false
    var memoryRefusalReason: String?
    @ObservationIgnored var memoryRetryDelay: Duration = .seconds(10)
    /// The model the picker has chosen. It lives here so the sidebar card's Start acts on the same choice.
    var selectedModelID: String? { didSet { dropProfileForSelection() } }
    /// What the chat picker offers. Embedding and speech models are served as API only.
    var chatModels: [LocalModel] { models.filter { $0.kind == .chat && $0.unsupported == nil } }
    var selectedModel: LocalModel? {
        let chat = chatModels
        let installed = chat.filter(\.installed)
        // With no choice yet, default to an installed model that fits: Start on a "tight" one can fail for memory.
        return chat.first { $0.id == selectedModelID }
            ?? chat.first { $0.id == status.model }
            ?? installed.first { ModelLibraryPolicy.fit($0) == .good }
            ?? installed.first
            ?? chat.first
    }
    var reply: String { response.text }
    let demo: Bool
    /// Only the streaming demo answers prompts; other demo states stay still for captures.
    let demoChat: Bool
    @ObservationIgnored var downloadTask: Task<CLI.Result, Error>?
    /// The `noodle model …` boundary. Tests replace it to drive failures and retries without a runner.
    @ObservationIgnored var runCommand: @Sendable ([String], TimeInterval) async -> CLI.Result = { arguments, timeout in
        await CLI.run(arguments, timeout: timeout)
    }

    var busy: Bool { activity != nil }
    /// True when the running model lists the `vision` capability in `GET /v1/models`.
    private(set) var inputSupport = ModelInputSupport()
    var acceptsImages: Bool { inputSupport.images }
    var acceptsVideo: Bool { inputSupport.video }
    /// An installed speech-to-text model that can stand in for a model that can't hear.
    var transcriptionModel: String? { models.first { $0.kind == .speechToText && $0.installed }?.id }
    var canAttachAudio: Bool { inputSupport.audio || (status.phase == .ready && transcriptionModel != nil) }
    var audioUnavailableReason: String {
        String(localized: "The selected model can’t hear audio. Install a speech-to-text model such as Qwen 3 ASR to transcribe it first.")
    }

    init(demo: Bool, demoState: DemoState = .installed, chatHistory: ModelChatHistory? = nil, assistantStore: ModelAssistantStore? = nil,
         agent: ChatAgentSession? = nil) {
        self.agent = agent ?? ChatAgentSession()
        self.demo = demo
        speeds = ModelSpeeds(home: demo ? nil : NoodlePaths.resolve().root)
        assistants = assistantStore ?? ModelAssistantStore(home: demo ? nil : NoodlePaths.resolve().root)
        demoChat = demo && demoState == .streaming
        chat = chatHistory ?? ModelChatHistory(home: demo ? nil : NoodlePaths.resolve().root)
        tools.undoFolder = chat.home.map(ModelToolSession.undoFolder)
        folders = ModelFolderStore(home: chat.home)
        // Only the real app, which owns a history on disk; previews and tests never touch the engine.
        if !demo, chatHistory == nil { self.agent.sweepLeftovers() }
        guard demo else { return }
        hasLoaded = true
        let bytes: UInt64 = 3_349_516_256
        let installed = [.installed, .starting, .thinking, .running, .runningPair, .receiving, .memoryShort].contains(demoState)
        models = [LocalModel(id: "gemma4", name: "Gemma 4 E2B", bytes: bytes, installed: installed, downloadable: true)] + (demoState == .runningPair ? [Self.demoSecondChat] : [])
        switch demoState {
        case .available, .installed:
            break
        case .firstRun:
            models = [LocalModel(id: "qwen3.5-4b", name: "Qwen 3.5 4B", bytes: 3_060_000_000, installed: false, downloadable: true, backend: .mlx),
                      LocalModel(id: "gemma4", name: "Gemma 4 E2B", bytes: bytes, installed: false, downloadable: true),
                      LocalModel(id: "huge-70b", name: "Llama 70B", bytes: 40_000_000_000, installed: false, downloadable: true, backend: .mlx)]
            for i in models.indices { models[i].license = ModelLicense(id: "Apache-2.0", url: nil) }
        case .downloading:
            activity = .command(.download("gemma4"))
            downloadProgress = .init(phase: .downloading, receivedBytes: 1_424_000_000, totalBytes: bytes)
        case .verifying:
            activity = .command(.download("gemma4"))
            downloadProgress = .init(phase: .verifying, receivedBytes: bytes, totalBytes: bytes)
        case .starting:
            activity = .command(.start("gemma4"))
            polledLoad = .init(stage: .reading, fraction: 0.62)
        case .running, .runningPair, .receiving, .memoryShort:
            status = .init(phase: .ready, model: "gemma4", baseURL: URL(string: "http://127.0.0.1:11345/v1"),
                           workloadBaseURL: URL(string: "http://192.168.64.1:11345/v1"),
                           contextTokens: 32768, cpuMoELayers: 12, expertLayers: 40)
            residentBytes = 3_650_000_000
            response.showDemo(text: demoState == .receiving
                              ? "I’m running locally on this Mac. You can"
                              : "I’m running locally on this Mac. You can send requests from a Mac app, a Compose service, or a k3s pod.",
                              receiving: demoState == .receiving)
            if demoState == .receiving { activity = .prompt }
        case .thinking:
            status = .init(phase: .ready, model: "gemma4", baseURL: URL(string: "http://127.0.0.1:11345/v1"), contextTokens: 32768)
            let id = chat.appendUser("What is 17 × 24?", modelID: status.model)
            chat.appendAssistant(ModelReasoning.open + "17 × 24 is 17 × 20 plus 17 × 4: 340 + 68." + ModelReasoning.close
                                 + "17 × 24 = 408.", state: .completed, conversationID: id, thinkingSeconds: 12)
        case .mlxRunning, .mlxReceiving, .streaming:
            models = [LocalModel(id: "qwen3-0.6b-mlx", name: "Qwen 3 0.6B · 4-bit", bytes: 351_383_618,
                                 installed: true, downloadable: true, backend: .mlx)]
            status = .init(phase: .ready, model: "qwen3-0.6b-mlx", baseURL: URL(string: "http://127.0.0.1:11345/v1"),
                           backend: .mlx)
            response.showDemo(text: demoState == .mlxReceiving
                              ? "I’m running Qwen locally on this Mac. You can"
                              : "I’m running Qwen locally on this Mac through MLX.",
                              receiving: demoState == .mlxReceiving)
            if demoState == .mlxReceiving { activity = .prompt }
        case .failed:
            problem = Problem(title: String(localized: "Download failed"),
                              detail: String(localized: "The connection dropped before Gemma 4 E2B finished downloading."),
                              retry: .download("gemma4"))
        }
        if demoState == .memoryShort { memoryRefused = true }
        if demoState == .streaming {
            Task { await runPrompt("Tell me a story about a lighthouse.", modelID: status.model,
                                   operation: Self.demoStream(Self.demoStory, endless: true)) }
            return
        }
        if [.running, .receiving, .mlxRunning, .mlxReceiving, .memoryShort].contains(demoState) {
            let id = chat.appendUser("Where are you running?", modelID: status.model)
            if demoState == .running || demoState == .mlxRunning || demoState == .memoryShort {
                chat.appendAssistant(response.text, state: .completed, conversationID: id)
            }
        }
    }

    func dismissProblem() { problem = nil }
    func dismissMemoryRefusal() { memoryRefused = false; memoryRefusalReason = nil }

    func finishImport(_ result: Result<URL, Error>) async {
        switch result {
        case .success(let url): await importWeights(url)
        case .failure(let error):
            let failure = error as NSError
            guard failure.domain != NSCocoaErrorDomain || failure.code != CocoaError.userCancelled.rawValue else { return }
            problem = Problem(title: String(localized: "Couldn’t import the model"), detail: error.localizedDescription)
        }
    }

    /// Watches the runner while the Models page is visible. Ends when the view's task is cancelled.
    func watchServer(interval: Duration = .seconds(4)) async {
        await poll(every: interval, runFirst: false) { await pollStatus() }
    }

    /// Re-reads only the runner status. A runner that disappeared on its own raises a restartable problem,
    /// and any route change (stopped, restarted, named route lost) replaces what Connections shows.
    func pollStatus(fetch: (() async throws -> LocalModelStatus)? = nil) async {
        guard !demo, !busy else { return }
        let next: LocalModelStatus
        do {
            if let fetch { next = try await fetch() } else {
                let output = try checked(await runCommand(["model", "status", "--json"], 10))
                next = try JSONDecoder().decode(LocalModelStatus.self, from: Data(output.utf8))
            }
        } catch { return }
        // A command may have started while the status call was in flight; it reloads on its own.
        guard !busy, !Task.isCancelled else { return }
        if ModelServerWatch.exitedOnItsOwn(previous: status, current: next), problem == nil {
            problem = Problem(title: String(localized: "The model server stopped"),
                              detail: String(localized: "It exited without being asked to. Start it again to keep using this model."),
                              retry: status.model.map { .start($0) })
        }
        if next.model != status.model { generationMetrics = nil }
        if next != status { status = next }
        if ModelUsage.residentChanged(residentBytes, next.residentBytes) { residentBytes = next.residentBytes }
    }

    /// Reads the runner status during a chat, when polling is paused.
    func reloadStatus() async throws {
        status = try JSONDecoder().decode(LocalModelStatus.self, from: Data(checked(await runCommand(["model", "status", "--json"], 10)).utf8))
    }

    func refresh() async {
        guard !demo, !busy else { return }
        activity = .refresh
        defer { activity = nil }
        do {
            try await load()
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = Problem(title: String(localized: "Couldn’t refresh Models"), detail: error.localizedDescription)
        }
    }

    func load() async throws {
        let run = runCommand
        async let catalog = run(["model", "catalog", "--json"], 10)
        async let service = run(["model", "status", "--json"], 10)
        let (catalogResult, statusResult) = try await (checked(catalog), checked(service))
        try Task.checkCancellation()
        models = try JSONDecoder().decode([LocalModel].self, from: Data(catalogResult.utf8))
        status = try JSONDecoder().decode(LocalModelStatus.self, from: Data(statusResult.utf8))
        hasLoaded = true
    }

    func connectionKey() async -> String? {
        guard !demo, !busy else { return nil }
        activity = .copyKey
        defer { activity = nil }
        do {
            return try await endpoint().apiKey
        } catch {
            problem = Problem(title: String(localized: "Couldn’t copy the API key"), detail: error.localizedDescription)
            try? await load()
            return nil
        }
    }

    /// Asks the running server whether its model reads images. Any failure means no.
    func refreshImageSupport() async {
        guard !demo else {
            let on = status.phase == .ready
            inputSupport = .init(images: on, video: on, audio: on)
            return
        }
        guard status.phase == .ready, let target = try? await endpoint() else { inputSupport = .init(); return }
        var request = URLRequest(url: target.baseURL.appendingPathComponent("models"), timeoutInterval: 5)
        request.setValue("Bearer \(target.apiKey)", forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let data = try? await URLSession(configuration: configuration).data(for: request).0
        inputSupport = data.map { ModelChatMedia.support(modelsJSON: $0, model: target.model) } ?? .init()
    }

    /// The server key without the busy state `connectionKey` shows, for work that follows a model switch.
    func serverKey() async -> String? {
        demo ? nil : try? await endpoint().apiKey
    }

    func endpoint() async throws -> LocalModelEndpoint {
        let output = try checked(await runCommand(["model", "endpoint", "--json"], 10))
        return try JSONDecoder().decode(LocalModelEndpoint.self, from: Data(output.utf8))
    }
}

extension ModelsPageStore {
    func checked(_ result: CLI.Result) throws -> String {
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.code == 0 else {
            // BoundedInvocation reports a cancelled task as 130; that is a stop, not a failure to show.
            if result.code == 130 { throw CancellationError() }
            if result.code == 124 {
                throw ModelPageError(message: String(localized: "The command timed out. Try again."))
            }
            let details = output.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("{") }
            if let index = details.lastIndex(where: { $0.hasPrefix("noodle: ") }) {
                let first = details[index].dropFirst("noodle: ".count)
                let lines = [String(first)] + details.dropFirst(index + 1).map(String.init)
                throw ModelPageError(message: String(lines.joined(separator: "\n").prefix(300)))
            }
            throw ModelPageError(message: details.last.map(String.init) ?? String(localized: "The model command failed (\(result.code))."))
        }
        return output
    }
}

extension ModelsPageStore {
    func newChat() {
        guard !busy else { return }
        chat.beginNewConversation()
        clearPromptPresentation()
    }

    func selectConversation(_ id: UUID) {
        guard !busy, chat.conversations.contains(where: { $0.id == id }) else { return }
        chat.select(id)
        clearPromptPresentation()
    }

    /// The calling view asks for confirmation before invoking this local deletion.
    func deleteConversation(_ id: UUID) {
        guard !busy else { return }
        let wasSelected = chat.selectedID == id
        // Its container and copy have no other way to go.
        if agent.conversationID == id { Task { await agent.end() } }
        chat.delete(id)
        if wasSelected { clearPromptPresentation() }
    }

    private func clearPromptPresentation() {
        response.clear()
        generationMetrics = nil
        problem = nil
        memoryRefused = false
        memoryRefusalReason = nil
    }

    func cancelPrompt() { response.cancel() }

    func retryLastMessage() async {
        guard let last = chat.current?.messages.last(where: { $0.role == .user }) else { return }
        // After a model switch the send starts a new chat; truncating first would lose the old message.
        if chat.current?.modelID != status.model {
            var attachments = chat.attachmentSet(last.attachments ?? [])
            attachments.documents = last.documents ?? []
            await test(last.content, attachments: attachments)
        } else { await resend(last.id, text: last.content) }
    }

    /// A canceled refresh still owns `activity` until it unwinds; wait briefly so a reopened page does not skip its refresh.
    func refreshWhenIdle() async {
        var waited = 0
        while busy, waited < 40, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)); waited += 1 }
        await refresh()
    }

    typealias PromptOperation = @MainActor ([LocalModelChat.Message],
                                            @escaping @MainActor (String) -> Void,
                                            @escaping @MainActor (ModelGenerationMetrics) -> Void) async throws -> Void

    static let demoStory = "The lamp at Gull Point had burned every night for ninety years, and Ines had tended it for thirty of them. "
        + "Each evening she climbed the hundred and twelve steps, wound the clockwork, trimmed the wick and wrote the weather in the log."
    static let demoReply = "Here is a short answer from the demo stream. It finishes on its own."

    /// Emits `text` a word at a time. `endless` repeats it until the task is cancelled, which a fast real model never allows.
    static func demoStream(_ text: String, endless: Bool, interval: Duration = .milliseconds(60)) -> PromptOperation {
        { _, emit, _ in
            let words = text.split(separator: " ").map { $0 + " " }
            repeat {
                for word in words {
                    try await Task.sleep(for: interval)
                    emit(String(word))
                }
            } while endless
        }
    }
}

struct ModelPageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension ModelsPageStore {
    /// The second installed chat model of the `runningPair` demo.
    static let demoSecondChat = LocalModel(id: "qwen3-0.6b-mlx", name: "Qwen 3 0.6B · 4-bit", bytes: 351_383_618,
                                           installed: true, downloadable: true, backend: .mlx)
}
