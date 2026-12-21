import Foundation
import Testing
@testable import NoodleApp

/// Same answer for every text, at a chosen width; `sizes` cycles per call to fake a model that changes mid-run.
private final class SizedEmbedder: ModelFolderEmbedding, @unchecked Sendable {
    let model = "fake-embed"
    private let lock = NSLock()
    private var sizes: [Int]
    init(_ sizes: Int...) { self.sizes = sizes }

    func embed(_ texts: [String]) async throws -> [[Float]] {
        let size = lock.withLock { () -> Int in
            let next = sizes[0]
            if sizes.count > 1 { sizes.removeFirst() }
            return next
        }
        return texts.map { _ in Array(repeating: 1, count: size) }
    }
}

/// Answers the first call, then fails as a restarted server would.
private final class FailingEmbedder: ModelFolderEmbedding, @unchecked Sendable {
    let model = "fake-embed"
    private let lock = NSLock()
    private var calls = 0
    func embed(_ texts: [String]) async throws -> [[Float]] {
        let call = lock.withLock { calls += 1; return calls }
        guard call == 1 else { throw ModelPromptError("server went away") }
        return texts.map { _ in [1, 0] }
    }
}

@Suite struct ModelFolderSafetyTests {
    private func folder(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-folder-safety.\(UUID())")
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return root
    }

    /// "open notes.md", "reveal run.sh" or nil: what a click does, without comparing full resolved paths.
    private func click(_ file: String, in root: URL, indexed: Set<String>, reveal: Bool = false) -> String? {
        switch ModelFolderCitation.action(for: target(file), root: root, indexed: indexed, reveal: reveal) {
        case .open(let url)?: "open " + url.lastPathComponent
        case .reveal(let url)?: "reveal " + url.lastPathComponent
        case nil: nil
        }
    }

    private func target(_ file: String) -> ModelFolderPrompt.Target { .init(folder: UUID(), file: file, page: nil, line: 1) }

    @Test func citationsOpenOnlyIndexedDocumentsInsideTheFolder() throws {
        let root = try folder(["notes.md": "notes", "run.sh": "#!/bin/sh\necho hi\n", "tool.md": "looks like text"])
        let outside = try folder(["secret.md": "outside"])
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape.md"), withDestinationURL: outside.appendingPathComponent("secret.md"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("tool.md").path)
        let indexed: Set = ["notes.md", "run.sh", "tool.md", "escape.md"]
        #expect(click("notes.md", in: root, indexed: indexed) == "open notes.md")
        #expect(click("notes.md", in: root, indexed: indexed, reveal: true) == "reveal notes.md")
        // A link that points out of the folder is refused even though the index lists it.
        #expect(click("escape.md", in: root, indexed: indexed) == nil)
        // A real file the index does not list is refused.
        #expect(click("notes.md", in: root, indexed: ["run.sh"]) == nil)
        // Scripts and anything executable are shown in Finder, never opened.
        #expect(click("run.sh", in: root, indexed: indexed) == "reveal run.sh")
        #expect(click("tool.md", in: root, indexed: indexed) == "reveal tool.md")
        #expect(ModelFolderCitation.clickableSchemes == ["https", "mailto", "noodle-source"])
    }

    @Test func pagesAndProfilesThatCouldActAreRevealedNotOpened() throws {
        let names = ["page.html", "image.svg", "wifi.mobileconfig", "app.jnlp", "plain.txt", "report.pdf"]
        let root = try folder(Dictionary(uniqueKeysWithValues: names.map { ($0, "x") }))
        defer { try? FileManager.default.removeItem(at: root) }
        let indexed = Set(names)
        for name in ["page.html", "image.svg", "wifi.mobileconfig", "app.jnlp"] { #expect(click(name, in: root, indexed: indexed) == "reveal " + name) }
        for name in ["plain.txt", "report.pdf"] { #expect(click(name, in: root, indexed: indexed) == "open " + name) }
    }

    @Test func theIndexListsItsFilesWithoutLoadingVectors() throws {
        var index = ModelFolderIndex(model: "m")
        try index.append(.init(path: "a.md", size: 1, modified: 0, chunkCount: 1), chunks: [.init(file: "a.md", page: nil, line: 1, text: "a")], vectors: [[1]])
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-index-paths.\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let id = UUID()
        try index.write(id, home: home)
        #expect(ModelFolderIndex.indexedPaths(id, home: home) == ["a.md"])
        #expect(ModelFolderIndex.indexedPaths(UUID(), home: home).isEmpty)
    }

    @MainActor @Test func passagesDoNotPushOutThePersonsFourthDocument() async throws {
        let store = ModelsPageStore(demo: true)
        let documents = (1 ... 4).map { ModelChatDocument(name: "d\($0).txt", text: "x", pages: nil, truncated: false) }
        let source = ModelFolderPrompt.Source(folder: UUID(), folderName: "Docs", chunk: .init(file: "a.md", page: nil, line: 1, text: "alpha"))
        store.folders.pending = [source]
        var set = ModelAttachmentSet()
        set.documents = documents + [try #require(ModelFolderPrompt.document([source]))]
        await store.runPrompt("q", modelID: "m", attachments: set) { _, _, _ in }
        let sent = store.chat.current?.messages.first?.documents ?? []
        #expect(sent.map(\.name) == documents.map(\.name) + ["Sources from Docs"])
        #expect(store.folders.pending.isEmpty)
    }

    @Test func passagesAddedToAPromptStayUnderTheirByteCap() {
        func source(_ bytes: Int) -> ModelFolderPrompt.Source {
            .init(folder: UUID(), folderName: "D", chunk: .init(file: "a.md", page: nil, line: 1, text: String(repeating: "a", count: bytes)))
        }
        #expect(ModelFolderPrompt.fitting([source(5_000), source(5_000), source(5_000)]).count == 2)
        let one = ModelFolderPrompt.fitting([source(50_000), source(10)])
        #expect(one.count == 1 && one[0].chunk.text.utf8.count < ModelFolderPrompt.maximumBytes)
    }

    @Test func aNewVectorSizeDropsOldEntriesAndAMixedOneFailsInPlainWords() async throws {
        let root = try folder(["a.md": "alpha", "b.md": "beta"])
        defer { try? FileManager.default.removeItem(at: root) }
        let (first, _) = try await ModelFolderIndexer.update(root: root, previous: nil, embedder: SizedEmbedder(6))
        #expect(first.dimensions == 6)
        let (second, summary) = try await ModelFolderIndexer.update(root: root, previous: first, embedder: SizedEmbedder(3))
        #expect(second.dimensions == 3 && summary.reused == 0 && second.files.count == 2)
        await #expect(throws: ModelPromptError.self) {
            try await ModelFolderIndexer.update(root: root, previous: nil, embedder: SizedEmbedder(4, 5))
        }
    }

    @Test func aServerErrorKeepsWhatWasIndexed() async throws {
        let root = try folder(["a.md": "alpha", "b.md": "beta"])
        defer { try? FileManager.default.removeItem(at: root) }
        let (index, summary) = try await ModelFolderIndexer.update(root: root, previous: nil, embedder: FailingEmbedder())
        #expect(index.files.map(\.path) == ["a.md"])
        #expect(!index.complete && summary.error == "server went away")
    }

    @Test func aStoppedRefreshKeepsEntriesForFilesItNeverReached() async throws {
        let root = try folder(["a.md": "alpha", "b.md": "beta"])
        defer { try? FileManager.default.removeItem(at: root) }
        let (first, _) = try await ModelFolderIndexer.update(root: root, previous: nil, embedder: SizedEmbedder(2))
        try Data("alpha changed, longer".utf8).write(to: root.appendingPathComponent("a.md"))
        let (second, summary) = try await ModelFolderIndexer.update(root: root, previous: first, embedder: FailingEmbedder())
        #expect(!second.complete && summary.error == "server went away")
        #expect(second.files.map(\.path) == ["b.md"])
    }

    @Test func anIndexFileWithAnAbsurdVectorSizeIsRefused() {
        var data = Data("NFI1".utf8)
        let header = Data(#"{"model":"m","dimensions":9223372036854775807,"files":[],"chunks":[],"complete":true}"#.utf8)
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(header)
        #expect(throws: ModelFolderIndex.Failure.self) { try ModelFolderIndex(data: data) }
    }
}
