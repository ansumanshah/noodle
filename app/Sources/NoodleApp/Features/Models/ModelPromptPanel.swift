import SwiftUI
import NoodleModels

/// Chat owns the entire available height; only the transcript scrolls.
struct ModelPromptPanel: View {
    let store: ModelsPageStore
    var selectedModel: LocalModel?
    var openLibrary: () -> Void = {}
    @State private var prompt = ""
    @State private var images: [ModelDraftImage] = []
    @State private var documents: [ModelDraftDocument] = []
    /// The user message being edited and the draft to restore on Escape. Sending replaces the message and drops everything after it.
    @State private var editing: (id: UUID, saved: ModelComposerDraft)?
    @State private var video: ModelDraftVideo?
    @State private var audio: ModelDraftAudio?
    /// Advances once a second while the model thinks, so the elapsed time redraws between tokens.
    @State private var tick = 0

    private var composerState: ModelComposerState {
        guard store.status.phase == .ready else { return .unavailable }
        if store.activity == .prompt {
            if store.response.state == .cancelling { return .cancelling }
            return store.response.canCancel ? .responding : .busy
        }
        if store.agentOn, store.agent.phase == .starting { return .preparing }
        return store.busy ? .busy : .ready
    }

    private var recommended: LocalModel? { ModelLibraryPolicy.recommended(store.chatModels) }

    private var isEmpty: Bool {
        store.chat.current?.messages.isEmpty != false && store.reply.isEmpty && store.activity != .prompt
    }

    private var nextStep: ModelChatStep? {
        guard store.status.phase != .ready else { return nil }
        if let id = ModelLibraryPolicy.downloadingID(store.activity), let model = store.models.first(where: { $0.id == id }) {
            return .downloading(model, store.downloadProgress, cancelling: store.cancellingDownload)
        }
        if let recommended { return .download(recommended) }
        guard let model = selectedModel, model.installed else { return nil }
        return store.status.phase == .starting || isStarting ? .starting(model, store.load) : .start(model)
    }

    private func act() {
        switch nextStep {
        case .download(let model): Task { await store.perform(.download(model.id)) }
        case .start(let model): Task { await store.perform(.start(model.id)) }
        default: break
        }
    }

    private var chatModelName: String? {
        guard let id = store.chat.current?.modelID ?? store.status.model ?? selectedModel?.id else { return nil }
        return store.models.first(where: { $0.id == id })?.name ?? LocalModel.displayName(forID: id)
    }

    // Conversations are listed in the sidebar under the Chat row.
    var body: some View {
        VStack(spacing: 0) {
            if isEmpty {
                ModelChatWelcomeView(ready: store.status.phase == .ready, step: nextStep, openLibrary: openLibrary,
                                     act: act, cancel: store.cancelDownload)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                transcript
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
            if store.memoryRefused {
                ModelMemoryNote(busy: store.busy, reason: store.memoryRefusalReason,
                                retry: { Task { await store.retryLastMessage() } }, dismiss: store.dismissMemoryRefusal)
                    .padding(.bottom, Space.s).transition(.opacity)
            }
            if let approval = store.tools.pendingApproval {
                ModelToolApprovalCard(approval: approval, decide: store.tools.decide)
                    .frame(maxWidth: ModelsChrome.readingWidth).padding(.horizontal, Space.page).transition(.opacity)
            }
            composer
        }
        // New Chat lives in the window toolbar, so the draft resets when the conversation changes.
        .onChange(of: store.chat.current?.id) { prompt = ""; images = []; video = nil; audio = nil; documents = []; editing = nil }
        .sheet(isPresented: Bindable(store).showsAssistants) { ModelAssistantsSheet(store: store) }
        .motion(Motion.standard, value: isEmpty)
        .motion(Motion.standard, value: store.memoryRefused)
        .motion(Motion.standard, value: store.status.fullContextTokens)
        .motion(Motion.standard, value: store.tools.pendingApproval?.id)
    }

    @ViewBuilder private var transcript: some View {
        let reply = ModelReasoning(store.reply)
        ModelChatTranscriptView(
            conversationID: store.chat.current?.id,
            messages: store.chat.current?.messages ?? [],
            liveText: store.activity == .prompt ? reply.answer : "",
            fallbackText: store.chat.current?.messages.isEmpty != false ? reply.answer : "",
            receiving: store.activity == .prompt,
            tools: ModelToolState(live: store.activity == .prompt ? store.tools.live : [], expanded: store.tools.expanded,
                                  undoable: store.tools.undoable),
            reasoning: store.activity == .prompt ? liveReasoning(reply) : .init(),
            onThink: { store.tools.toggle($0) },
            onAction: messageAction,
            onTool: { action, call in if action == .undo { store.undoTool(call) } else { store.tools.toggle(call.id) } })
            .task(id: store.response.isThinking) {
                while store.response.isThinking, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    tick += 1
                }
            }
    }

    private func liveReasoning(_ reply: ModelReasoning) -> ModelLiveReasoning {
        _ = tick
        return .init(text: reply.reasoning, thinking: reply.thinking, seconds: store.response.thinkingElapsed)
    }

    /// Add folder shows only while this chat lets the model use tools.
    private var addFolder: (() -> Void)? {
        guard (store.chat.current?.settings ?? ModelChatSettings()).usesTools else { return nil }
        return { store.chooseFolder() }
    }

    private var searchFolder: (() -> Void)? {
        store.demo ? nil : { store.chooseSearchFolder() }
    }

    private func messageAction(_ action: ModelMessageAction, _ message: ModelChatMessage) {
        let messages = store.chat.current?.messages ?? []
        switch action {
        case .delete: store.deleteMessage(message.id)
        case .regenerate:
            guard let index = messages.firstIndex(where: { $0.id == message.id }),
                  let user = messages[..<index].last(where: { $0.role == .user }) else { return }
            Task { await store.resend(user.id, text: user.content) }
        case .edit: beginEdit(message)
        case .copy: break
        }
    }

    private var draft: ModelComposerDraft {
        ModelComposerDraft(text: prompt, images: images, video: video, audio: audio, documents: documents)
    }

    private func load(_ draft: ModelComposerDraft) {
        prompt = draft.text; images = draft.images; video = draft.video; audio = draft.audio; documents = draft.documents
    }

    private func beginEdit(_ message: ModelChatMessage) {
        guard !store.busy, message.role == .user else { return }
        let set = store.chat.attachmentSet(message.attachments ?? [])
        // Keep the draft already being edited, so Escape always goes back to what was typed before.
        let saved = editing?.saved ?? draft
        load(ModelComposerDraft(text: message.content, images: set.images.compactMap { ModelDraftImage($0) },
                                video: set.video.flatMap { ModelDraftVideo($0) }, audio: set.audio.map { ModelDraftAudio(clip: $0) },
                                documents: (message.documents ?? []).map { ModelDraftDocument(document: $0) }))
        editing = (message.id, saved)
    }

    private func cancelEdit() {
        guard let editing else { return }
        load(editing.saved)
        self.editing = nil
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let issue = store.chat.persistenceIssue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Status.warningInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Conversation history: \(issue)")
            }
            ModelChatGenerationStatus(store: store)
            if store.status.phase != .ready, !isEmpty, store.models.contains(where: \.installed) {
                Label(store.status.phase == .starting || isStarting
                      ? store.load?.line(bytes: store.selectedModel?.bytes)
                          ?? String(localized: "Loading the model. Chat will be ready when the server is running.")
                      : String(localized: "Start a model with the Start button to chat."),
                      systemImage: store.status.phase == .starting || isStarting ? "hourglass" : "info.circle")
                    .contentTransition(.numericText())
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.xs)
            }
            if let note = ModelContextNote.text(store.status) {
                Label(note, systemImage: "memorychip")
                    .contentTransition(.numericText())
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.xs)
                    .transition(.opacity)
            }
            if editing != nil {
                Label("Editing message. Esc to cancel.", systemImage: "pencil")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, Space.xs)
            }
            if !store.chatFolders.isEmpty { ModelToolFolderChips(folders: store.chatFolders, remove: store.removeFolder) }
            if !store.searchFolders.isEmpty { ModelFolderChips(store: store) }
            ChatAgentBar(store: store)
            ModelPromptComposer(text: $prompt, state: composerState, send: send, stop: {
                                    if editing != nil { cancelEdit() } else if store.agentOn { store.stopAgentRun() } else { store.cancelPrompt() } },
                                modelName: chatModelName, modelReady: store.status.phase == .ready,
                                modelChoices: store.chatModels.filter(\.installed).map { PickerOption(id: $0.id, label: $0.name) },
                                selectedModelID: store.selectedModel?.id, selectModel: { store.selectedModelID = $0 },
                                images: $images, canAttach: store.acceptsImages,
                                video: $video, audio: $audio, documents: $documents, cancelsEdit: editing != nil, canAttachVideo: store.acceptsVideo,
                                canAttachAudio: store.canAttachAudio, audioUnavailableReason: store.audioUnavailableReason,
                                addFolder: addFolder, searchFolder: searchFolder, conversationID: store.chat.current?.id)
            ModelChatStatsFooter(metrics: store.generationMetrics, modelName: chatModelName, streaming: store.activity == .prompt,
                                 contextLimit: store.contextLimit)
        }
        .task(id: "\(store.status.model ?? "")-\(store.status.phase == .ready)") { await store.refreshImageSupport() }
        .task {
            // `--demo-attach-image=<file>` puts one image in the composer for headless captures.
            if store.demo, images.isEmpty, let path = DemoFlags.value("--demo-attach-image="),
               let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = ModelDraftImage(data) { images = [image] }
        }
        .onChange(of: store.acceptsImages) { _, accepts in if !accepts { images = [] } }
        .onChange(of: store.acceptsVideo) { _, accepts in if !accepts { video = nil } }
        .onChange(of: store.canAttachAudio) { _, accepts in if !accepts { audio = nil } }
        .frame(maxWidth: ModelsChrome.readingWidth)
        .padding(.horizontal, Space.page).padding(.top, Space.m).padding(.bottom, Space.panel)
        .frame(maxWidth: .infinity)
    }

    private var isStarting: Bool {
        if case .command(.start) = store.activity { return true }
        return false
    }

    private func send() {
        let attached = ModelAttachmentSet(images: images.map(\.jpeg), video: video?.clip, audio: audio?.clip,
                                          documents: documents.map(\.document))
        guard composerState.canSend(prompt, hasAttachments: !attached.isEmpty) else { return }
        let submitted = prompt
        guard submitted.utf8.count <= ModelChatHistory.maximumConversationBytes / 2 else {
            // The store reports the validation error; preserve the draft for editing.
            Task { await store.test(submitted) }
            return
        }
        let edited = editing?.id
        prompt = ""
        images = []
        video = nil
        audio = nil
        documents = []
        editing = nil
        if let edited { Task { await store.resend(edited, text: submitted, edited: attached) } } else {
            Task { await store.test(submitted, attachments: attached) }
        }
    }
}
