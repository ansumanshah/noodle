import Foundation

/// Brings a folder's index up to date: unchanged files (same size and modification time) keep their passages and
/// vectors, new and changed files are read and embedded, removed files drop out.
enum ModelFolderIndexer {
    static let batchSize = 16
    /// About 20,000 passages keep an index near 100 MB with 1,024-wide vectors; files past it count as left out.
    static let maximumPassages = 20_000

    struct Progress: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    /// What the chip reports once indexing ends.
    struct Summary: Codable, Equatable, Sendable {
        var files = 0
        var passages = 0
        /// Files taken from the previous index without reading them again.
        var reused = 0
        /// Files that turned out to be binary, empty or a scanned PDF.
        var unreadable = 0
        /// Files longer than the per-file text cap; only their start is searched.
        var shortened = 0
        var hidden = 0
        var unsupported = 0
        var tooLarge = 0
        var overLimit = 0
        /// Set when the model server failed part way; what was indexed before it is kept.
        var error: String?
    }

    /// Stops between batches when the task is cancelled and returns what it has, marked incomplete, so the work so
    /// far is kept and the next run picks up the rest.
    /// When the model now returns vectors of another size, the old entries are dropped and every file is read again.
    static func update(root: URL, previous: ModelFolderIndex?, embedder: some ModelFolderEmbedding,
                       onProgress: @Sendable (Progress) async -> Void = { _ in }) async throws -> (ModelFolderIndex, Summary) {
        do {
            return try await run(root: root, previous: previous, embedder: embedder, onProgress: onProgress)
        } catch is ModelFolderIndex.Failure {
            throw sizeError
        }
    }

    private static var sizeError: ModelPromptError {
        ModelPromptError(String(localized: "The embedding model returned vectors of different sizes, so the folder couldn’t be indexed. Restart the model and try again."))
    }

    private static func run(root: URL, previous: ModelFolderIndex?, embedder: some ModelFolderEmbedding,
                            onProgress: @Sendable (Progress) async -> Void) async throws -> (ModelFolderIndex, Summary) {
        let scan = ModelFolderScan.scan(root)
        var summary = Summary(hidden: scan.hidden, unsupported: scan.unsupported, tooLarge: scan.tooLarge, overLimit: scan.overLimit)
        var old = previous?.model == embedder.model ? previous?.entries() ?? [:] : [:]
        var index = ModelFolderIndex(model: embedder.model)
        // One short probe: a model that now returns another vector size makes every old entry unusable.
        if let previous, !old.isEmpty {
            if try await embedder.embed(["size check"]).first?.count == previous.dimensions {
                index.dimensions = previous.dimensions
            } else {
                old = [:]
            }
        }
        var stopped = false
        var reached = 0
        files: for (number, stamp) in scan.files.enumerated() {
            reached = number
            if Task.isCancelled { stopped = true; break }
            if index.chunks.count >= maximumPassages {
                summary.overLimit += scan.files.count - number
                break
            }
            if let entry = old[stamp.path], entry.file.size == stamp.size, entry.file.modified == stamp.modified {
                index.files.append(entry.file)
                index.chunks += entry.chunks
                index.vectors += entry.vectors
                summary.reused += 1
            } else {
                guard let read = try? ModelFolderScan.passages(of: root.appendingPathComponent(stamp.path), file: stamp.path),
                      !read.chunks.isEmpty else {
                    summary.unreadable += 1
                    await onProgress(Progress(done: number + 1, total: scan.files.count))
                    continue
                }
                var vectors: [[Float]] = []
                for start in stride(from: 0, to: read.chunks.count, by: batchSize) {
                    let batch = read.chunks[start ..< min(start + batchSize, read.chunks.count)].map(\.text)
                    do {
                        vectors += try await embedder.embed(batch)
                    } catch where Task.isCancelled {
                        stopped = true
                        break files
                    } catch {
                        summary.error = error.localizedDescription
                        stopped = true
                        break files
                    }
                }
                let file = ModelFolderIndex.File(path: stamp.path, size: stamp.size, modified: stamp.modified, chunkCount: read.chunks.count)
                try index.append(file, chunks: read.chunks, vectors: vectors)
                if read.shortened { summary.shortened += 1 }
            }
            await onProgress(Progress(done: number + 1, total: scan.files.count))
        }
        if stopped {
            // Files the loop never reached keep their cached embeddings so the next refresh doesn't recompute them.
            for stamp in scan.files[reached...] {
                guard let entry = old[stamp.path], entry.file.size == stamp.size, entry.file.modified == stamp.modified else { continue }
                guard index.chunks.count + entry.chunks.count <= maximumPassages else { break }
                index.files.append(entry.file)
                index.chunks += entry.chunks
                index.vectors += entry.vectors
            }
        }
        index.complete = !stopped
        summary.files = index.files.count
        summary.passages = index.chunks.count
        return (index, summary)
    }
}
