import Foundation
import NoodleModels

/// One tool call as the transcript shows it and chat history keeps it.
struct ModelToolCall: Identifiable, Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case running, done, failed, denied, undone }

    /// Ours, not the model's: model call ids repeat across rounds.
    let id: String
    let name: String
    /// The model's JSON arguments, kept short: a write's whole content would otherwise be saved with the chat.
    let arguments: String
    var state: State
    /// The compact line: "Read example.com · 12 KB".
    var summary: String
    /// Result excerpt or the error in plain words, shown when the card is expanded.
    var detail: String
    /// An image the tool returned, as a file name in `ModelChatAttachments`; the transcript shows it under the card.
    var image: String?

    init(id: String = UUID().uuidString, name: String, arguments: String, state: State = .running,
         summary: String, detail: String = "", image: String? = nil) {
        self.image = image
        self.id = id
        self.name = name
        self.arguments = String(arguments.prefix(2_000))
        self.state = state
        self.summary = summary
        self.detail = detail
    }

    /// What the model gets back about this call in later turns: the saved excerpt (capped at 1,200 bytes), else the summary.
    var result: String { detail.isEmpty ? summary : detail }

    /// Saved arguments are cut at 2,000 characters; a cut one is no longer JSON, and servers parse it.
    var validArguments: String {
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) == nil ? "{}" : arguments
    }
}

/// A call the model asked for in one streamed round.
struct ModelToolRequest: Equatable, Sendable {
    let id: String
    let name: String
    let arguments: String
}

/// The built-in tools: three read-only, one write that always asks.
enum ModelTools {
    static let maximumRounds = 5
    /// Text handed back to the model per call. Local models have small contexts.
    static let maximumResultBytes = 32_000

    static func definitions(folders: [String]) -> [[String: Any]] {
        func tool(_ name: String, _ description: String, _ properties: [String: String]) -> [String: Any] {
            ["type": "function", "function": [
                "name": name, "description": description,
                "parameters": ["type": "object", "required": Array(properties.keys).sorted(),
                               "properties": properties.mapValues { ["type": "string", "description": $0] }],
            ] as [String: Any]]
        }
        var tools = [tool("read_web_page", "Read the text of a public https web page.", ["url": "The https address of the page."])]
        guard !folders.isEmpty else { return tools }
        let list = folders.joined(separator: ", ")
        tools += [
            tool("list_folder", "List the files in a folder the user shared. Shared folders: \(list)",
                 ["path": "Absolute path of a shared folder or a folder inside one."]),
            tool("read_file", "Read a text file inside a shared folder. Shared folders: \(list)",
                 ["path": "Absolute path of the file."]),
            tool("write_file", "Create or replace a text file inside a shared folder. The user approves every write. Shared folders: \(list)",
                 ["path": "Absolute path of the file.", "content": "The whole new content of the file."]),
        ]
        return tools
    }

    static func argument(_ key: String, in json: String) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let value = object[key] as? String else {
            throw ModelToolError(String(localized: "The model sent the request without a \(key)."))
        }
        return value
    }

    static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    /// What the model reads back: the text, cut to `maximumResultBytes` and marked when cut.
    static func modelText(_ text: String) -> String {
        let cut = ModelDocumentText.truncate(text, toBytes: maximumResultBytes)
        return cut.cut ? cut.text + "\n[Cut to fit.]" : cut.text
    }

    static func excerpt(_ text: String) -> String { ModelDocumentText.truncate(text, toBytes: 1_200).text }
}
