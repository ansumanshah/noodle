import Foundation
import Observation

/// Search folders of every chat, their indexing state and the sources of the turn in flight.
@MainActor @Observable
final class ModelFolderStore {
    enum Phase: Equatable {
        /// No embedding model is installed; the chip offers to download one.
        case needsModel
        /// The model server is not running yet; indexing starts once it is.
        case waiting
        case indexing(ModelFolderIndexer.Progress)
        case ready(ModelFolderIndexer.Summary)
        /// Cancelled; what was indexed so far is searched and kept for next time.
        case stopped(ModelFolderIndexer.Summary)
        case failed(String)

        var isIndexing: Bool { if case .indexing = self { true } else { false } }
    }

    @ObservationIgnored let home: URL?
    private(set) var folders: [ModelSearchFolder] = []
    private(set) var phases: [UUID: Phase] = [:]
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var cache: [UUID: ModelFolderIndex] = [:]
    /// Sources added to the prompt being answered; `linked` uses them once when the answer is saved.
    @ObservationIgnored var pending: [ModelFolderPrompt.Source] = []

    /// A nil home keeps everything in memory, for previews and tests.
    init(home: URL?) {
        self.home = home
        folders = home.map(ModelSearchFolder.load) ?? []
    }

    func attached(to conversation: UUID?) -> [ModelSearchFolder] {
        guard let conversation else { return [] }
        return folders.filter { $0.conversations.contains(conversation) }
    }

    func setPhase(_ phase: Phase, for id: UUID) { phases[id] = phase }

    /// Attaching a folder another chat already uses shares its index.
    @discardableResult
    func attach(_ url: URL, to conversation: UUID) throws -> ModelSearchFolder {
        let path = url.resolvingSymlinksInPath().path
        if let index = folders.firstIndex(where: { folder in folder.resolve()?.url.resolvingSymlinksInPath().path == path }) {
            if !folders[index].conversations.contains(conversation) { folders[index].conversations.append(conversation) }
            save()
            return folders[index]
        }
        let folder = ModelSearchFolder(id: UUID(), name: url.lastPathComponent, bookmark: try ModelSearchFolder.bookmark(for: url),
                                       conversations: [conversation])
        folders.append(folder)
        save()
        return folder
    }

    /// The index file goes once no chat uses the folder.
    func detach(_ id: UUID, from conversation: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].conversations.removeAll { $0 == conversation }
        if folders[index].conversations.isEmpty {
            cancel(id)
            folders.remove(at: index)
            phases[id] = nil
            cache[id] = nil
            if let home { try? FileManager.default.removeItem(at: ModelFolderIndex.file(id, home: home)) }
        }
        save()
    }

    func cancel(_ id: UUID) { tasks[id]?.cancel() }

    /// Indexes in the background; progress shows on the chip. A second call while one runs does nothing.
    /// The previous index is read inside the task, never on the main actor.
    func index(_ id: UUID, embedder: some ModelFolderEmbedding) {
        guard tasks[id] == nil, let folder = folders.first(where: { $0.id == id }) else { return }
        let home = home
        let cached = cache[id]
        phases[id] = .indexing(.init(done: 0, total: 0))
        // The store lives as long as the Models page store, so the run holds it strongly.
        tasks[id] = Task.detached(priority: .utility) {
            let outcome: Result<(ModelFolderIndex, ModelFolderIndexer.Summary), Error>
            if let resolved = folder.resolve() {
                let root = resolved.url
                if let renewed = resolved.renewed { await MainActor.run { self.renew(id, bookmark: renewed) } }
                let started = root.startAccessingSecurityScopedResource()
                defer { if started { root.stopAccessingSecurityScopedResource() } }
                do {
                    let previous = cached ?? home.flatMap { ModelFolderIndex.read(id, home: $0) }
                    let result = try await ModelFolderIndexer.update(root: root, previous: previous, embedder: embedder) { progress in
                        await MainActor.run { self.phases[id] = .indexing(progress) }
                    }
                    if let home { try result.0.write(id, home: home) }
                    outcome = .success(result)
                } catch { outcome = .failure(error) }
            } else {
                outcome = .failure(ModelPromptError(String(localized: "The folder was moved to the Trash or deleted. Remove it and attach it again.")))
            }
            await MainActor.run { self.finish(id, outcome) }
        }
    }

    private func renew(_ id: UUID, bookmark: Data) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].bookmark = bookmark
        save()
    }

    /// Keeps only the indexes of this chat's folders in memory; the rest load again from disk when needed.
    func trimCache(keeping conversation: UUID?) {
        let kept = Set(attached(to: conversation).map(\.id))
        cache = cache.filter { kept.contains($0.key) }
    }

    private func finish(_ id: UUID, _ outcome: Result<(ModelFolderIndex, ModelFolderIndexer.Summary), Error>) {
        tasks[id] = nil
        guard folders.contains(where: { $0.id == id }) else {
            // Removed while indexing: the run may have written its file after the removal.
            if let home { try? FileManager.default.removeItem(at: ModelFolderIndex.file(id, home: home)) }
            return
        }
        switch outcome {
        case .success(let (index, summary)):
            cache[id] = index
            if let error = summary.error {
                phases[id] = .failed(error)
            } else {
                phases[id] = index.complete ? .ready(summary) : .stopped(summary)
            }
        case .failure(let error) where error is CancellationError || (error as? URLError)?.code == .cancelled:
            phases[id] = .stopped(.init())
        case .failure(let error):
            phases[id] = .failed(error.localizedDescription)
        }
    }

    /// The best passages across this chat's folders, best first. Indexes built with another model are skipped.
    func sources(for question: String, conversation: UUID?, embedder: some ModelFolderEmbedding) async throws -> [ModelFolderPrompt.Source] {
        trimCache(keeping: conversation)
        let chatFolders = attached(to: conversation)
        guard !chatFolders.isEmpty else { return [] }
        let cached = cache, home = home, model = embedder.model
        // Index files can be tens of MB: read and decode them off the main actor.
        let indexes = await Task.detached(priority: .userInitiated) {
            chatFolders.compactMap { folder -> (ModelSearchFolder, ModelFolderIndex)? in
                guard let index = cached[folder.id] ?? home.flatMap({ ModelFolderIndex.read(folder.id, home: $0) }),
                      index.model == model, !index.chunks.isEmpty else { return nil }
                return (folder, index)
            }
        }.value
        for (folder, index) in indexes { cache[folder.id] = index }
        guard !indexes.isEmpty else { return [] }
        let query = try await embedder.embedQuery(question)
        return await Task.detached(priority: .userInitiated) {
            indexes.flatMap { folder, index in
                ModelFolderRetriever.top(ModelFolderPrompt.maximumSources, query: query, in: index).map {
                    (ModelFolderPrompt.Source(folder: folder.id, folderName: folder.name, chunk: $0.chunk), $0.score)
                }
            }
            .sorted { $0.1 > $1.1 }.prefix(ModelFolderPrompt.maximumSources).map(\.0)
        }.value
    }

    /// The answer with its citations linked, using and clearing the pending sources.
    func linked(_ answer: String) -> String {
        defer { pending = [] }
        return ModelFolderPrompt.linked(answer, sources: pending)
    }

    private func save() {
        guard let home else { return }
        try? ModelSearchFolder.save(folders, home: home)
    }
}
