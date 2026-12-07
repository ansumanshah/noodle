import Foundation
import PDFKit
import UniformTypeIdentifiers

/// A document attached to a message: its name and extracted text only. The original path is never kept.
struct ModelChatDocument: Codable, Equatable, Sendable {
    let name: String
    let text: String
    /// Set for PDFs.
    let pages: Int?
    /// True when the text was cut to fit the per-file cap or the chat's context budget.
    let truncated: Bool
    /// Set for web pages: the host the text came from.
    var source: String? = nil

    /// What a chip shows next to the name: page count for a PDF, size otherwise, with the host first for a web page.
    var detail: String {
        var base = pages.map { $0 == 1 ? String(localized: "1 page") : String(localized: "\($0) pages") }
            ?? ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        if let source { base = source + " · " + base }
        return truncated ? base + " · " + String(localized: "shortened") : base
    }
}

/// Text extraction, size limits and the request layout for chat documents.
enum ModelDocumentText {
    static let maximumBytes = 200_000
    static let maximumPerMessage = 4
    static let maximumInputBytes = 40_000_000

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let extraExtensions: Set<String> = ["md", "markdown", "toml", "yaml", "yml", "ini", "log", "tsv", "rs", "zig", "go"]

    static func isDocument(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extraExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return [UTType.pdf, .text, .sourceCode, .json, .commaSeparatedText].contains { type.conforms(to: $0) }
    }

    static let pickerTypes: [UTType] = [.pdf, .text, .sourceCode, .json, .commaSeparatedText] + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }

    /// Document files on a pasteboard (paste and drag).
    static func files(in pasteboard: NSPasteboard) -> [URL] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return urls.filter(isDocument)
    }

    static func extract(url: URL) throws -> ModelChatDocument {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maximumInputBytes else { throw Failure(String(localized: "\(url.lastPathComponent) is too large to attach.")) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw Failure(String(localized: "\(url.lastPathComponent) couldn’t be read."))
        }
        return try extract(data: data, name: url.lastPathComponent)
    }

    static func extract(data: Data, name: String) throws -> ModelChatDocument {
        var pages: Int?
        var text: String
        if data.starts(with: Data("%PDF-".utf8)) {
            guard let pdf = PDFDocument(data: data) else { throw Failure(String(localized: "\(name) couldn’t be read.")) }
            pages = pdf.pageCount
            text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n\n")
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw Failure(String(localized: "\(name) has no text to read. Scanned PDFs aren’t supported."))
            }
        } else {
            guard !data.prefix(8_192).contains(0), let decoded = String(data: data, encoding: .utf8) else {
                throw Failure(String(localized: "\(name) isn’t a text file, so it can’t be attached."))
            }
            text = decoded
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Failure(String(localized: "\(name) is empty.")) }
        }
        let cut = truncate(text, toBytes: maximumBytes)
        return ModelChatDocument(name: name, text: cut.text, pages: pages, truncated: cut.cut)
    }

    /// Cuts at a character boundary.
    static func truncate(_ text: String, toBytes limit: Int) -> (text: String, cut: Bool) {
        guard text.utf8.count > limit else { return (text, false) }
        var bytes = Array(text.utf8.prefix(max(0, limit)))
        while !bytes.isEmpty, String(bytes: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return (String(decoding: bytes, as: UTF8.self), true)
    }

    /// With a context budget set, later files give way first and a file that no longer fits keeps whatever room is left.
    static func fit(_ documents: [ModelChatDocument], promptBytes: Int, budget: Int?) -> [ModelChatDocument] {
        guard let budget else { return documents }
        var room = budget - promptBytes
        return documents.map { document in
            room -= 64 + document.name.utf8.count * 2
            let cut = truncate(document.text, toBytes: max(0, room))
            room -= cut.text.utf8.count
            return cut.cut ? ModelChatDocument(name: document.name, text: cut.text, pages: document.pages, truncated: true, source: document.source) : document
        }
    }

    /// One delimited block per file, then the prompt, so any text model can use the files.
    static func layout(prompt: String, documents: [ModelChatDocument]) -> String {
        guard !documents.isEmpty else { return prompt }
        let blocks = documents.map { document in
            let name = document.name.replacingOccurrences(of: "\n", with: " ")
            let note = document.truncated ? "\n[The rest of this file was left out to fit the size limit.]" : ""
            return "[File: \(name)]\n\(document.text)\(note)\n[End of file: \(name)]"
        }
        return (blocks + (prompt.isEmpty ? [] : [prompt])).joined(separator: "\n\n")
    }
}

/// A document waiting in the composer.
struct ModelDraftDocument: Identifiable {
    let id = UUID()
    let document: ModelChatDocument
}
