import Foundation
import NoodleModels

/// `noodle mcp`: the chat's read-only tools as an MCP server, one JSON-RPC 2.0 message per stdio line (ADR 0028).
/// File tools see only the folders in `MCPFolders`, read again on every call so `noodle mcp folders rm` applies at once.
struct MCPServer: Sendable {
    /// Newest first. A client asking for another version gets the newest, as the spec allows.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// Agents have bigger contexts than local models, but most warn past about 25k tokens.
    static let maximumResultBytes = 100_000

    let version: String
    let folders: @Sendable () -> [String]
    var readPage: @Sendable (URL) async throws -> String = MCPServer.page

    // MARK: - JSON-RPC

    /// The reply line for one received line, or nil for a notification.
    func reply(to line: Data) async -> Data? {
        guard let message = try? JSONSerialization.jsonObject(with: line) else {
            return encode(Self.error(NSNull(), -32700, "Parse error"))
        }
        return await handle(message).map(encode)
    }

    func handle(_ message: Any) async -> [String: Any]? {
        guard let message = message as? [String: Any], message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String else {
            return Self.error((message as? [String: Any])?["id"] ?? NSNull(), -32600, "Invalid Request")
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return Self.result(id, [
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "noodle", "version": version],
                "instructions": "Noodle's read-only tools. File tools work inside the folders the user shared with `noodle mcp folders add`.",
            ])
        case "ping": return Self.result(id, [:])
        case "tools/list": return Self.result(id, ["tools": Self.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else { return Self.error(id, -32602, "Unknown tool: \(name)") }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                return Self.result(id, ["content": [["type": "text", "text": Self.cut(try await call(name, arguments))]], "isError": false])
            } catch {
                return Self.result(id, ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default: return Self.error(id, -32601, "Method not found: \(method)")
        }
    }

    private func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
    }

    static func result(_ id: Any, _ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
    static func error(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func cut(_ text: String) -> String {
        guard text.utf8.count > maximumResultBytes else { return text }
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: maximumResultBytes)
        while UTF8.isContinuation(text.utf8[end]) { end = text.utf8.index(before: end) }
        return String(text[..<end]) + "\n[Cut to fit.]"
    }

    // MARK: - Tools

    static var tools: [[String: Any]] {
        func tool(_ name: String, _ description: String, _ properties: [String: String], required: [String]) -> [String: Any] {
            ["name": name, "description": description, "annotations": ["readOnlyHint": true],
             "inputSchema": ["type": "object", "required": required,
                             "properties": properties.mapValues { ["type": "string", "description": $0] }]]
        }
        let path = "Absolute path inside a folder the user shared with agents (`noodle mcp folders list`)."
        return [
            tool("read_web_page", "Read the text of a public https web page. Private and local addresses are refused.",
                 ["url": "The https address of the page."], required: ["url"]),
            tool("list_folder", "List the files in a shared folder or a folder inside one. Without a path, lists the first shared folder.",
                 ["path": path], required: []),
            tool("read_file", "Read a text file (up to 1 MB) inside a shared folder.", ["path": path], required: ["path"]),
            tool("search_folder", "Find lines containing some text (case-insensitive) in the text files under a shared folder.",
                 ["path": path, "query": "The text to find."], required: ["path", "query"]),
        ]
    }

    private func call(_ name: String, _ arguments: [String: Any]) async throws -> String {
        func argument(_ key: String) throws -> String {
            guard let value = arguments[key] as? String, !value.isEmpty else { throw ModelToolError("The request has no \(key).") }
            return value
        }
        if name == "read_web_page" {
            guard let url = URL(string: try argument("url")), url.host?.isEmpty == false else { throw ModelToolError("That is not a web address.") }
            return try await readPage(url)
        }
        let folders = folders()
        guard !folders.isEmpty else {
            throw ModelToolError("No folders are shared with agents yet. The user can add one with: noodle mcp folders add <absolute-folder>")
        }
        do {
            switch name {
            case "list_folder":
                let listing = try ModelToolFiles.list(arguments["path"] as? String ?? "", folders: folders)
                return listing.count > 500 ? listing.text + "\n[First 500 of \(listing.count) shown.]" : listing.text
            case "read_file": return try ModelToolFiles.read(try argument("path"), folders: folders).text
            default: return try Self.search(try argument("query"), in: try argument("path"), folders: folders)
            }
        } catch let error as ModelToolError where error.message == String(localized: "That path is outside the folders you added to this chat.") {
            throw ModelToolError("That path is outside the folders shared with agents (`noodle mcp folders list`).")
        }
    }

    /// Matching lines as `path:line: text`. Every file goes through `ModelToolFiles.read`, so links that leave the
    /// approved folders, binary files and files over 1 MB are skipped.
    // shortcut: a linear scan with file, byte and match caps; upgrade to an index if agents search big trees.
    static func search(_ query: String, in path: String, folders: [String],
                       maximumFiles: Int = 5_000, maximumBytes: Int = 200_000_000, maximumHits: Int = 200) throws -> String {
        let root = try ModelToolFiles.resolve(path, in: folders).path
        let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var hits: [String] = [], scanned = 0, bytes = 0, stopped: String?
        files: while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if scanned == maximumFiles { stopped = "Stopped after \(maximumFiles) files; search a subfolder."; break }
            if bytes >= maximumBytes { stopped = "Stopped after reading \(maximumBytes / 1_000_000) MB; search a subfolder."; break }
            scanned += 1
            guard let file = try? ModelToolFiles.read(url.path, folders: folders) else { continue }
            bytes += file.bytes
            for (number, line) in file.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.localizedCaseInsensitiveContains(query) {
                if hits.count == maximumHits { stopped = "First \(maximumHits) matches; search for something narrower."; break files }
                hits.append("\(url.path):\(number + 1): \(line.prefix(300))")
            }
        }
        let body = hits.isEmpty ? "No matches in \(scanned) files." : hits.joined(separator: "\n")
        return stopped.map { body + "\n[" + $0 + "]" } ?? body
    }

    /// The chat's `read_web_page`: https only, private addresses refused by name, DNS answer and connected address.
    @Sendable static func page(_ url: URL) async throws -> String {
        let fetched = try await ModelWebPage.fetch(url, forModel: true)
        let html = String(data: fetched.data, encoding: .utf8) ?? String(decoding: fetched.data, as: UTF8.self)
        let page = fetched.plain ? (title: nil, body: html) : ModelWebPage.read(html)
        return (page.title.map { "# \($0)\n\n" } ?? "") + "Source: \(url.absoluteString)\n\n" + page.body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
