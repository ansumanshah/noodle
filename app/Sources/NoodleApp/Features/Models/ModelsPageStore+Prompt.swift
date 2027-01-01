import Foundation
import NoodleCore
import NoodleModels

extension ModelsPageStore {
    /// `attachments` are already reduced by the composer: JPEG images, sampled video frames, 16 kHz WAV audio.
    func test(_ prompt: String, attachments: ModelAttachmentSet = .init()) async {
        if demoChat {
            await runPrompt(prompt, modelID: status.model, attachments: attachments, operation: Self.demoStream(Self.demoReply, endless: false))
            return
        }
        guard !demo, !busy, status.phase == .ready,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        // A model that can't hear gets the transcript instead.
        let transcribe: ((ModelAudioClip) async throws -> String)? = inputSupport.audio ? nil : { [self] clip in
            guard let model = transcriptionModel else { throw ModelPromptError(audioUnavailableReason) }
            return try await ModelChatMedia.transcribe(clip, model: model, endpoint: try await endpoint())
        }
        var attachments = attachments
        // Passages from this chat's search folders go after the person's files and do not count toward their limit.
        if let sources = await folderSources(for: prompt) { attachments.documents.append(sources) }
        await runPrompt(prompt, modelID: status.model, refreshOnFailure: true, attachments: attachments, transcribe: transcribe) { [self] messages, onText, onMetrics in
            try await restoreChosenContext()
            let target = try await endpoint()
            try Task.checkCancellation()
            guard target.model == status.model.map(MLXServeLaunch.modelID) else { throw ModelPromptError(String(localized: "The running model changed. Refresh Models and try again.")) }
            defer { waitingForMemory = false }
            let (settings, definitions, runTool) = toolRunner()
            try await ModelMemoryRefusal.retrying(delay: memoryRetryDelay, onWait: { [self] in waitingForMemory = $0 }, {
                try await ModelPromptStream.send(messages: messages, to: target, settings: settings, tools: definitions,
                                                 runTool: runTool, takeImages: { [tools] in tools.takeImages() },
                                                 smallerContext: { [self] in await useSmallerContext() },
                                                 rounds: agent.isOn(for: chat.current?.id) ? agent.limits.rounds : ModelTools.maximumRounds, onText: onText, onMetrics: onMetrics)
            })
        }
    }

    /// Restarts the running model with half its context, never less than the history this chat asks to keep.
    /// False when it cannot go smaller or did not load.
    func useSmallerContext() async -> Bool {
        guard let model = status.model else { return false }
        let result = await runCommand(["model", "_smaller-context", model] + chosenContextArguments(for: model), Command.start(model).timeout)
        guard result.code == 0, (try? await reloadStatus()) != nil else { return false }
        return status.phase == .ready
    }

    /// Passes on the "History kept" a person set for this chat, so a memory shortage never cuts below it.
    /// Nothing when the open chat belongs to another model.
    func chosenContextArguments(for model: String) -> [String] {
        guard let current = chat.current, current.modelID == nil || current.modelID == model,
              let chosen = current.settings?.clamped.contextLength else { return [] }
        return ["--min-context", String(chosen)]
    }

    /// Loads the model again with its full context when it was reduced to less than the history this chat keeps.
    func restoreChosenContext() async throws {
        guard let model = status.model, let full = status.fullContextTokens, let now = status.contextTokens,
              let chosen = chat.current?.settings?.clamped.contextLength, now < min(chosen, full) else { return }
        let start = Command.start(model)
        _ = try checked(await runCommand(["model"] + start.arguments + chosenContextArguments(for: model), start.timeout))
        try await reloadStatus()
    }

    /// The request boundary is injectable so context and terminal history can be checked without a runner.
    func runPrompt(_ prompt: String, modelID: String?, refreshOnFailure: Bool = false,
                   attachments: ModelAttachmentSet = .init(),
                   transcribe: ((ModelAudioClip) async throws -> String)? = nil,
                   operation: @escaping @MainActor ([LocalModelChat.Message],
                                                   @escaping @MainActor (String) -> Void,
                                                   @escaping @MainActor (ModelGenerationMetrics) -> Void) async throws -> Void) async {
        guard !busy, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        guard prompt.utf8.count <= ModelChatHistory.maximumConversationBytes / 2 else {
            problem = Problem(title: String(localized: "Message is too long"), detail: String(localized: "Shorten this message before sending it."))
            return
        }
        activity = .prompt
        // A click on the last reply's reasoning must not flip this one.
        tools.expanded.subtract([ModelReasoningText.liveKey(thinking: true), ModelReasoningText.liveKey(thinking: false)])
        problem = nil
        memoryRefused = false
        memoryRefusalReason = nil
        generationMetrics = nil
        defer { activity = nil }
        if chat.current?.modelID != nil && chat.current?.modelID != modelID { chat.beginNewConversation() }
        let (system, budget) = systemPromptAndBudget()
        var attachments = attachments
        attachments.images = Array(attachments.images.prefix(ModelChatAttachments.maximumPerMessage))
        // Documents only shrink to the budget when the chat sets one; otherwise each file's own cap applies.
        let documentCap = ModelDocumentText.maximumPerMessage + (folders.pending.isEmpty ? 0 : 1)
        attachments.documents = ModelDocumentText.fit(Array(attachments.documents.prefix(documentCap)),
                                                      promptBytes: prompt.utf8.count,
                                                      budget: chat.current?.settings?.contextBudgetBytes == nil ? nil : budget)
        let text = ModelDocumentText.layout(prompt: prompt, documents: attachments.documents)
        let context = chat.current?.requestMessages(fitting: text, budget: budget) ?? []
        let conversationID = chat.appendUser(prompt, modelID: modelID, attachments: chat.saveAttachments(attachments),
                                             documents: attachments.documents)
        // Earlier turns go as text only; media rides on the message it was attached to.
        let earlier = (system.isEmpty ? [] : [LocalModelChat.Message(role: .system, content: system)]) + context
        let user = LocalModelChat.Message(role: .user, content: text, imageURLs: attachments.images.map(ModelChatAttachments.dataURL),
                                          videos: attachments.video.map { [$0.message] } ?? [],
                                          audios: attachments.audio.map { [$0.message] } ?? [])
        let audio = attachments.audio
        await response.run { [self] onText in
            var user = user
            if let audio, let transcribe { user = user.replacingAudio(with: try await transcript(of: audio, using: transcribe, in: conversationID), source: audio.name) }
            try await operation(earlier + [user], onText) { [self] metrics in generationMetrics = metrics }
        }
        let state: ModelChatMessage.State = switch response.state {
        case .completed: .completed
        case .cancelled: .cancelled
        default: .failed
        }
        chat.appendAssistant(folders.linked(response.text), state: state, conversationID: conversationID, tools: tools.live,
                             thinkingSeconds: response.thoughtSeconds)
        if state == .completed { recordSpeed(model: modelID) }
        if state == .completed, !demo { NotificationCenter.default.post(name: StarAsk.chatReplied, object: nil) }
        if let failure = response.failure {
            if response.memoryRefusal {
                memoryRefused = true
                memoryRefusalReason = response.memoryRefusalReason
            } else {
                problem = Problem(title: String(localized: "Couldn’t send message"), detail: failure)
            }
        }
        // Here and not in the Chat page: the reply can end while another page is open. In its own task, because Stop
        // cancels this one and the processes must still be ended.
        if agent.isOn(for: conversationID) { await Task { await agent.endTurn() }.value }
        activity = nil
        if response.failure != nil, refreshOnFailure { try? await load() }
    }
}
