import AppKit
import Foundation
import NoodleModels

/// Search folders: attach, index with the local embedding model, and add the best passages to a prompt.
extension ModelsPageStore {
    /// The catalog's small embedding model, offered when none is installed.
    static let defaultEmbeddingModelID = "qwen3-embedding-0.6b"

    /// The catalog's embedding model first, so another app's embedder found on this Mac is never picked over it.
    var embeddingModel: LocalModel? {
        models.first { $0.id == Self.defaultEmbeddingModelID && $0.installed } ?? models.first { $0.kind == .embeddings && $0.installed }
    }
    var defaultEmbeddingModel: LocalModel? {
        models.first { $0.id == Self.defaultEmbeddingModelID } ?? models.first { $0.kind == .embeddings && $0.downloadable }
    }

    var searchFolders: [ModelSearchFolder] { folders.attached(to: chat.current?.id) }

    func chooseSearchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "Search Folder")
        panel.message = String(localized: "Choose a folder to ask about. Its files stay on this Mac and are never copied.")
        if panel.runModal() == .OK, let url = panel.url { attachSearchFolder(url) }
    }

    func attachSearchFolder(_ url: URL) {
        if chat.current == nil { chat.beginNewConversation() }
        guard let conversation = chat.current?.id else { return }
        do {
            let folder = try folders.attach(url, to: conversation)
            indexSearchFolder(folder.id)
        } catch {
            problem = Problem(title: String(localized: "Couldn’t attach the folder"), detail: error.localizedDescription)
        }
    }

    /// Starts (or resumes) indexing, or records what it waits for: an embedding model or the running server.
    func indexSearchFolder(_ id: UUID) {
        guard !demo else { return }
        guard let model = embeddingModel else { folders.setPhase(.needsModel, for: id); return }
        guard status.phase == .ready else { folders.setPhase(.waiting, for: id); return }
        folders.setPhase(.indexing(.init(done: 0, total: 0)), for: id)
        Task {
            do {
                folders.index(id, embedder: ModelFolderServerEmbedder(model: model.id, endpoint: try await endpoint()))
            } catch {
                folders.setPhase(.failed(error.localizedDescription), for: id)
            }
        }
    }

    /// Picks up folders that were waiting, and refreshes this chat's folders once per launch so changed files are found.
    func refreshSearchFolders() {
        folders.trimCache(keeping: chat.current?.id)
        for folder in searchFolders {
            switch folders.phases[folder.id] {
            case nil, .needsModel?, .waiting?: indexSearchFolder(folder.id)
            default: break
            }
        }
    }

    /// One click: downloads the default embedding model with the Library's own download, then indexes.
    func downloadEmbeddingModel() async {
        guard let model = defaultEmbeddingModel else { return }
        await perform(.download(model.id))
        refreshSearchFolders()
    }

    func removeSearchFolder(_ id: UUID) {
        guard let conversation = chat.current?.id else { return }
        folders.detach(id, from: conversation)
    }

    /// The passages for this prompt as one document, or nil when the chat has no searchable folder. A failed search
    /// is reported and the message goes without sources rather than not at all.
    func folderSources(for prompt: String) async -> ModelChatDocument? {
        folders.pending = []
        folders.trimCache(keeping: chat.current?.id)
        guard !searchFolders.isEmpty, let model = embeddingModel, status.phase == .ready,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            let embedder = ModelFolderServerEmbedder(model: model.id, endpoint: try await endpoint())
            folders.pending = ModelFolderPrompt.fitting(try await folders.sources(for: prompt, conversation: chat.current?.id, embedder: embedder))
        } catch {
            problem = Problem(title: String(localized: "Couldn’t search the folder"), detail: error.localizedDescription)
        }
        return ModelFolderPrompt.document(folders.pending)
    }
}
