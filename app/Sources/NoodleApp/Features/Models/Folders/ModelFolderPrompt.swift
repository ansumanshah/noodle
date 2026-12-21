import Foundation

/// The numbered passages added to a prompt, and the links that turn the answer's `[n]` into a way back to the file.
enum ModelFolderPrompt {
    static let maximumSources = 6
    /// Passages added to one prompt, about 3,000 tokens, so they leave room for the chat and the person's own files.
    static let maximumBytes = 12_000
    static let scheme = "noodle-source"

    struct Source: Equatable, Sendable {
        let folder: UUID
        let folderName: String
        let chunk: ModelFolderChunk

        /// "guide.md, line 12" or "report.pdf, page 3".
        var place: String {
            chunk.page.map { "\(chunk.file), page \($0)" } ?? "\(chunk.file), line \(chunk.line)"
        }
    }

    /// The best sources whose passages fit `maximumBytes` together; the first is always kept, cut to fit.
    static func fitting(_ sources: [Source], bytes limit: Int = maximumBytes) -> [Source] {
        var room = limit
        var kept: [Source] = []
        for source in sources {
            let size = source.chunk.text.utf8.count + source.place.utf8.count + 8
            if size <= room {
                kept.append(source)
                room -= size
            } else if kept.isEmpty {
                let text = ModelDocumentText.truncate(source.chunk.text, toBytes: max(0, limit - source.place.utf8.count - 8)).text
                let chunk = ModelFolderChunk(file: source.chunk.file, page: source.chunk.page, line: source.chunk.line, text: text)
                kept.append(Source(folder: source.folder, folderName: source.folderName, chunk: chunk))
                break
            } else {
                break
            }
        }
        return kept
    }

    /// One document holding every passage with its number, sent after the person's own files.
    static func document(_ sources: [Source]) -> ModelChatDocument? {
        guard !sources.isEmpty else { return nil }
        let names = Array(Set(sources.map(\.folderName))).sorted().joined(separator: ", ")
        let intro = """
        Passages found in the attached folder \(names). Use them when they answer the question, and cite each passage \
        you use by its number in square brackets, like [1]. If they don't contain the answer, say so.
        """
        let blocks = sources.enumerated().map { "[\($0.offset + 1)] \($0.element.place)\n\($0.element.chunk.text)" }
        return ModelChatDocument(name: String(localized: "Sources from \(names)"), text: ([intro] + blocks).joined(separator: "\n\n"),
                                 pages: nil, truncated: false)
    }

    /// `[2]` and `[1, 3]` become Markdown links to their sources; numbers with no source and existing links stay as written.
    static func linked(_ answer: String, sources: [Source]) -> String {
        guard !sources.isEmpty else { return answer }
        let citation = /\[(\d{1,2}(?:\s*,\s*\d{1,2})*)\](?![(\[:])/
        return answer.replacing(citation) { match in
            let numbers = match.output.1.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.allSatisfy({ (1 ... sources.count).contains($0) }) else { return String(match.output.0) }
            return "[" + numbers.map { "[\($0)](\(url(for: sources[$0 - 1]).absoluteString))" }.joined(separator: ", ") + "]"
        }
    }

    /// `noodle-source://<folder id>/<path>?page=3&line=12`. Only the folder id and relative path travel; the click
    /// resolves them against the folder's bookmark, so a saved chat cannot point outside an attached folder.
    static func url(for source: Source) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = source.folder.uuidString
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/-._~"))
        components.percentEncodedPath = "/" + (source.chunk.file.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        components.queryItems = [URLQueryItem(name: "line", value: String(source.chunk.line))]
            + (source.chunk.page.map { [URLQueryItem(name: "page", value: String($0))] } ?? [])
        return components.url ?? URL(fileURLWithPath: "/")
    }

    struct Target: Equatable {
        let folder: UUID
        let file: String
        let page: Int?
        let line: Int?
    }

    /// The source a link names; nil for other links and for paths that climb out of the folder.
    static func target(_ url: URL) -> Target? {
        guard url.scheme == scheme, let host = url.host(), let folder = UUID(uuidString: host) else { return nil }
        let file = String(url.path(percentEncoded: false).drop { $0 == "/" })
        let parts = file.split(separator: "/")
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func number(_ name: String) -> Int? { query.first { $0.name == name }?.value.flatMap(Int.init) }
        return Target(folder: folder, file: file, page: number("page"), line: number("line"))
    }
}
