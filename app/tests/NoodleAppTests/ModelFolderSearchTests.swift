import Foundation
import Testing
@testable import NoodleApp

/// Counts characters of a few letters, so similar text gets similar vectors without a model.
private final class FakeEmbedder: ModelFolderEmbedding, @unchecked Sendable {
    let model = "fake-embed"
    private let lock = NSLock()
    private var seen: [String] = []
    var embedded: [String] { lock.withLock { seen } }

    func embed(_ texts: [String]) async throws -> [[Float]] {
        lock.withLock { seen += texts }
        return texts.map { text in
            let lower = (text.components(separatedBy: "Query: ").last ?? text).lowercased()
            return ["a", "e", "o", "z", "q", "x"].map { letter in Float(lower.filter { String($0) == letter }.count) + 0.01 }
        }
    }
}

@Suite struct ModelFolderSearchTests {
    private func folder(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-folder-tests.\(UUID())")
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return root
    }

    @Test func chunksBreakAtLinesWithOverlapAndKeepLineNumbers() {
        let text = (1 ... 40).map { "line \($0) " + String(repeating: "w", count: 40) }.joined(separator: "\n")
        let chunks = ModelFolderChunker.chunks(text, file: "a.md", target: 300, overlap: 60)
        #expect(chunks.count > 5)
        #expect(chunks.first?.line == 1)
        #expect(chunks.allSatisfy { $0.text.count <= 300 })
        // Each chunk starts with the line its number names, and the last line of one chunk opens the next.
        for chunk in chunks { #expect(chunk.text.hasPrefix("line \(chunk.line) ")) }
        let firstLast = chunks[0].text.split(separator: "\n").last.map(String.init)
        #expect(chunks[1].text.hasPrefix(firstLast ?? "-"))
        #expect(chunks.last?.text.hasSuffix("line 40 " + String(repeating: "w", count: 40)) == true)
    }

    @Test func aVeryLongLineIsCutAndBlankTextGivesNothing() {
        let chunks = ModelFolderChunker.chunks(String(repeating: "x", count: 3_500), file: "min.js", target: 1_000, overlap: 100)
        #expect(chunks.count == 4)
        #expect(chunks.allSatisfy { $0.line == 1 && $0.text.count <= 1_000 })
        #expect(ModelFolderChunker.chunks("\n \n\r\n", file: "blank.txt").isEmpty)
    }

    @Test func indexRoundTripsThroughItsFile() throws {
        var index = ModelFolderIndex(model: "m")
        let chunks = [ModelFolderChunk(file: "a b/ü.pdf", page: 2, line: 1, text: "one"), ModelFolderChunk(file: "a b/ü.pdf", page: 3, line: 4, text: "two")]
        try index.append(.init(path: "a b/ü.pdf", size: 10, modified: 12.25, chunkCount: 2), chunks: chunks, vectors: [[3, 4], [0, 2]])
        index.complete = true
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-index-home.\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let id = UUID()
        try index.write(id, home: home)
        let read = try #require(ModelFolderIndex.read(id, home: home))
        #expect(read == index)
        #expect(read.vectors == [0.6, 0.8, 0, 1])
        // A cut file is refused, not misread.
        let data = try Data(contentsOf: ModelFolderIndex.file(id, home: home))
        #expect(throws: ModelFolderIndex.Failure.self) { try ModelFolderIndex(data: data.dropLast(2)) }
    }

    @Test func topKRanksByCosineAndIgnoresAWrongSizedQuery() throws {
        var index = ModelFolderIndex(model: "m")
        let rows: [(String, [Float])] = [("east", [1, 0]), ("north", [0, 5]), ("northeast", [1, 1])]
        for (name, vector) in rows {
            try index.append(.init(path: name, size: 1, modified: 0, chunkCount: 1), chunks: [.init(file: name, page: nil, line: 1, text: name)], vectors: [vector])
        }
        let hits = ModelFolderRetriever.top(2, query: [0, 10], in: index)
        #expect(hits.map(\.chunk.file) == ["north", "northeast"])
        #expect(abs(hits[0].score - 1) < 0.0001)
        #expect(ModelFolderRetriever.top(2, query: [1, 0, 0], in: index).isEmpty)
    }

    @Test func reindexingSkipsUnchangedFilesAndFindsChangedOnes() async throws {
        let root = try folder(["notes.md": "alpha notes", "src/main.swift": "let zebra = 1", ".secret": "hidden", "image.png": "png",
                               "node_modules/x.js": "ignored"])
        defer { try? FileManager.default.removeItem(at: root) }
        let first = FakeEmbedder()
        let (index, summary) = try await ModelFolderIndexer.update(root: root, previous: nil, embedder: first)
        #expect(index.complete)
        #expect(index.files.map(\.path) == ["notes.md", "src/main.swift"])
        #expect(summary.hidden == 2 && summary.unsupported == 1 && summary.reused == 0)

        try Data("quiz quiz".utf8).write(to: root.appendingPathComponent("src/main.swift"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: root.appendingPathComponent("src/main.swift").path)
        let second = FakeEmbedder()
        let (updated, again) = try await ModelFolderIndexer.update(root: root, previous: index, embedder: second)
        #expect(again.reused == 1)
        #expect(second.embedded == ["size check", "quiz quiz"])
        #expect(updated.chunks.map(\.text) == ["alpha notes", "quiz quiz"])

        // Another embedding model means every file is read again.
        struct Other: ModelFolderEmbedding {
            let model = "other"
            func embed(_ texts: [String]) async throws -> [[Float]] { texts.map { _ in [1, 2] } }
        }
        #expect(try await ModelFolderIndexer.update(root: root, previous: updated, embedder: Other()).1.reused == 0)
    }

    @Test func limitsAreCountedNotHidden() {
        var summary = ModelFolderIndexer.Summary(files: 3, passages: 9)
        #expect(ModelFolderStatus.line(.ready(summary)) == "3 files")
        summary.overLimit = 5
        summary.unreadable = 1
        #expect(ModelFolderStatus.line(.ready(summary)) == "3 files · 6 skipped")
        #expect(ModelFolderStatus.details(.ready(summary)).contains("5 files left out"))
        #expect(ModelFolderStatus.line(.indexing(.init(done: 2, total: 8))) == "Indexing 2 of 8 files")
    }

    @MainActor @Test func storeAnswersFromTheBestPassagesAndLinksCitations() async throws {
        let root = try folder(["zoo.md": "zzz zebra zone", "food.txt": "oats and apples, a hearty meal"])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelFolderStore(home: nil)
        let conversation = UUID()
        let attached = try store.attach(root, to: conversation)
        #expect(try store.attach(root, to: conversation).id == attached.id)
        store.index(attached.id, embedder: FakeEmbedder())
        for _ in 0 ..< 200 where !(store.phases[attached.id].map { if case .ready = $0 { true } else { false } } ?? false) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sources = try await store.sources(for: "zz zebra", conversation: conversation, embedder: FakeEmbedder())
        #expect(sources.first?.chunk.file == "zoo.md")
        #expect(try await store.sources(for: "zebra", conversation: UUID(), embedder: FakeEmbedder()).isEmpty)

        let document = try #require(ModelFolderPrompt.document(sources))
        #expect(document.text.contains("[1] zoo.md, line 1\nzzz zebra zone"))
        #expect(document.text.contains("[2] food.txt, line 1"))
        let prompt = ModelDocumentText.layout(prompt: "What lives here?", documents: [document])
        #expect(prompt.hasPrefix("[File: Sources from \(root.lastPathComponent)]"))
        #expect(prompt.hasSuffix("What lives here?"))

        store.pending = sources
        let answer = store.linked("Zebras [1], and oats [1, 2]. Not [9] or [x](y).")
        #expect(store.pending.isEmpty)
        let link = ModelFolderPrompt.url(for: sources[0]).absoluteString
        #expect(answer.hasPrefix("Zebras [[1](\(link))], and oats [[1](\(link)), [2]("))
        #expect(answer.hasSuffix("Not [9] or [x](y)."))
    }

    @Test func citationLinksRoundTripAndCannotLeaveTheFolder() throws {
        let id = UUID()
        let source = ModelFolderPrompt.Source(folder: id, folderName: "Docs", chunk: .init(file: "My Notes/a (1).pdf", page: 3, line: 7, text: ""))
        let url = ModelFolderPrompt.url(for: source)
        #expect(!url.absoluteString.contains("(") && !url.absoluteString.contains(" "))
        #expect(ModelFolderPrompt.target(url) == .init(folder: id, file: "My Notes/a (1).pdf", page: 3, line: 7))
        #expect(ModelFolderPrompt.target(try #require(URL(string: "noodle-source://\(id)/../etc/passwd"))) == nil)
        #expect(ModelFolderPrompt.target(try #require(URL(string: "https://\(id)/a.md"))) == nil)
    }
}
