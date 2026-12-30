import Foundation
import NoodleModels

struct ModelTrial {
    var answer: String
    var metrics: ModelGenerationMetrics?
    var memory: UInt64?

    var summary: String {
        var parts = [String]()
        if let speed = metrics?.decodeTokensPerSecond {
            parts.append(String(localized: "\(speed.formatted(.number.precision(.fractionLength(1)))) tok/s"))
        }
        if let first = metrics?.timeToFirstToken {
            parts.append(String(localized: "\(first.formatted(.number.precision(.fractionLength(2)))) s to first token"))
        }
        if let memory {
            parts.append(String(localized: "\(memory.formatted(.byteCount(style: .file))) after reply"))
        }
        return parts.joined(separator: " · ")
    }
}

extension ModelsPageStore {
    func apply(_ plan: ModelRecommendation) async -> Bool {
        guard !busy, !demo, status.phase == .stopped || (status.phase == .ready && status.model == plan.model.id),
              let model = chatModels.first(where: { $0.id == plan.model.id && $0.installed }) else { return false }
        await loadContainerMemory()
        let memory = ProcessInfo.processInfo.physicalMemory
        guard !busy, plan.estimate <= ModelMemoryBudget.free(totalMemory: memory, containerBytes: containerBytes),
              model.bytes == plan.model.bytes, model.backend == plan.model.backend,
              ModelMemoryBudget.fit(model, totalMemory: memory,
                                    containerBytes: containerBytes, keeping: plan.settings.contextLength) == .fits,
              status.phase == .stopped || (status.phase == .ready && status.model == model.id) else {
            problem = Problem(title: String(localized: "Setup changed"), detail: String(localized: "Refresh the library and try again."))
            return false
        }
        // Launch first. A failed start must leave the previous chat and its profile alone.
        activity = .command(.start(model.id))
        problem = nil
        do {
            let context = plan.settings.contextLength.map { ["--min-context", String($0)] } ?? []
            _ = try checked(await runCommand(["model", "serve", model.id] + context, Command.start(model.id).timeout))
            try await reloadStatus()
            guard status.phase == .ready, status.model == model.id else {
                throw ModelPageError(message: String(localized: "The model didn’t finish starting."))
            }
        } catch {
            activity = nil
            problem = Problem(title: Command.start(model.id).failureTitle, detail: error.localizedDescription)
            return false
        }
        activity = nil
        newChat()
        chat.configure(assistantID: nil, settings: plan.settings)
        selectedModelID = model.id
        return true
    }

    typealias TrialRequest = @MainActor (String, LocalModelEndpoint) async throws -> ModelTrial

    func compare(_ pair: [String], prompt: String, request: TrialRequest = ModelsPageStore.trial,
                 update: (String, ModelTrial?) -> Void) async throws {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !demo, !busy, status.phase == .stopped, pair.count == 2, Set(pair).count == 2,
              !text.isEmpty, text.utf8.count <= ModelChatHistory.maximumConversationBytes / 2,
              pair.allSatisfy({ id in chatModels.contains { $0.installed && $0.id == id && $0.source == nil } }) else {
            throw ModelPageError(message: String(localized: "Choose two installed models and a short prompt while the server is stopped."))
        }
        activity = .comparing
        defer { activity = nil }
        for id in pair {
            try Task.checkCancellation()
            update(id, nil)
            let result = try await compareOne(id, prompt: text, request: request)
            update(id, result)
        }
    }

    private func compareOne(_ id: String, prompt: String, request: TrialRequest) async throws -> ModelTrial {
        // Even on cancellation, collect the launch ID and release only that session.
        let run = runCommand
        let started = await Task { await run(["model", "_compare-start", id], Command.start(id).timeout) }.value
        let output = try checked(started)
        guard let session = output.split(whereSeparator: \.isNewline).last, UUID(uuidString: String(session)) != nil else {
            throw ModelPageError(message: String(localized: "Couldn’t identify the comparison server. Check Models before retrying."))
        }
        let outcome: Result<ModelTrial, Error>
        do {
            try Task.checkCancellation()
            let target = try await endpoint()
            guard target.model == MLXServeLaunch.modelID(id), target.baseURL.host == "127.0.0.1" else {
                throw ModelPageError(message: String(localized: "The local server changed."))
            }
            var reply = try await request(prompt, target)
            try Task.checkCancellation()
            let reading = await run(["model", "status", "--json"], 10)
            if reading.code == 0, let snapshot = try? JSONDecoder().decode(LocalModelStatus.self, from: Data(reading.output.utf8)),
               snapshot.model == id { reply.memory = snapshot.residentBytes }
            outcome = .success(reply)
        } catch { outcome = .failure(error) }
        _ = try checked(await Task { await run(["model", "_compare-stop", id, String(session)], 90) }.value)
        try Task.checkCancellation()
        return try outcome.get()
    }

    private static func trial(_ prompt: String, endpoint: LocalModelEndpoint) async throws -> ModelTrial {
        var text = ""
        var metrics: ModelGenerationMetrics?
        try await ModelPromptStream.send(messages: [.init(role: .user, content: prompt)], to: endpoint,
                                         settings: .init(temperature: 0, maxTokens: 512, thinking: false, tools: false),
                                         onText: { text += $0 }, onMetrics: { metrics = $0 })
        let answer = ModelReasoning(text).answer
        guard !answer.isEmpty else { throw ModelPageError(message: String(localized: "The model returned no answer.")) }
        return ModelTrial(answer: answer, metrics: metrics)
    }
}
