import AppKit
import Foundation
import NoodleModels

/// Web pages as chat documents. Fetching, the private-address guard and readability live in NoodleModels, shared with `noodle mcp`.
extension ModelWebPage {
    /// A lone http(s) link on a pasteboard (paste and drag).
    static func link(in pasteboard: NSPasteboard) -> URL? {
        guard let text = pasteboard.string(forType: .string) ?? (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.absoluteString else { return nil }
        return link(from: text)
    }

    static func link(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// `forModel` is the chat's `read_web_page` tool: https only, no private host even when typed, and a smaller cap.
    static func document(from url: URL, forModel: Bool = false) async throws -> ModelChatDocument {
        let page = try await fetch(url, forModel: forModel)
        return try document(html: page.data, url: url, plain: page.plain)
    }

    static func document(html data: Data, url: URL, plain: Bool = false) throws -> ModelChatDocument {
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let host = url.host ?? url.absoluteString
        let extracted = plain ? (title: nil, body: html) : read(html)
        let body = extracted.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count > 40 else { throw ModelDocumentText.Failure(String(localized: "\(host) has no readable text. Pages that load their content with scripts aren’t supported.")) }
        let cut = ModelDocumentText.truncate("Source: \(url.absoluteString)\n\n" + body, toBytes: ModelDocumentText.maximumBytes)
        return ModelChatDocument(name: extracted.title ?? host, text: cut.text, pages: nil, truncated: cut.cut, source: host)
    }
}
