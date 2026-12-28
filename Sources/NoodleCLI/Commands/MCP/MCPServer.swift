import Foundation
import NoodleModels

/// `noodle mcp`: the chat's read-only tools as an MCP server, one JSON-RPC 2.0 message per stdio line (ADR 0028),
/// plus the machine, container and database tools when turned on (ADR 0035, ADR 0048, ADR 0049).
/// File tools see only the folders in `MCPFolders`, read again on every call so `noodle mcp folders rm` applies at once.
struct MCPServer: Sendable {
    /// Newest first. A client asking for another version gets the newest, as the spec allows.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// Agents have bigger contexts than local models, but most warn past about 25k tokens.
    static let maximumResultBytes = 100_000

    let version: String
    let folders: @Sendable () -> [String]
    var readPage: @Sendable (URL) async throws -> String = MCPServer.page
    /// A call that runs past this answers with an error instead of holding the agent. Tests shorten it.
    var timeout: @Sendable (String) -> Duration = MCPServer.timeout
    /// `NOODLE_HOME`, where running machines leave their desktop sockets. Nil turns the `machine_*` tools off.
    var machines: MCPMachineTools?
    /// Nil unless the server was started with `--containers`.
    var containers: MCPContainerTools?
    /// Nil unless the server was started with `--databases`.
    var databases: MCPDatabaseTools?
    /// Images up to this size go back as image content; larger ones are refused.
    static let maximumImageBytes = 5_000_000

    static func timeout(_ tool: String) -> Duration {
        switch tool {
        case "read_web_page": .seconds(20)
        case "search_folder": .seconds(10)
        // A pull and a wait, or the command's own limit (at most 600 s) plus the calls around it.
        case "container_run": .seconds(900)
        case "container_exec": .seconds(620)
        case _ where MCPContainerTools.handles(tool): .seconds(30)
        // The helper stops itself first and says why.
        case _ where MCPDatabaseTools.handles(tool): .seconds(DatabaseClient.limit + 30)
        case _ where tool.hasPrefix("machine_"): .seconds(20)
        default: .seconds(5)
        }
    }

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
                "instructions": "Noodle's tools. File tools are read-only and work inside the folders the user shared with `noodle mcp folders add`. "
                    + "machine_* tools drive the desktop inside a Noodle machine, never the Mac's own screen: call machine_tree first, "
                    + "machine_screenshot only when the tree is not enough."
                    + (containers == nil ? "" : " container_* tools run throwaway test containers: container_run, then container_exec "
                        + "to fill or inspect them, then container_remove.")
                    + (databases == nil ? "" : " database_* tools read databases running in Noodle: database_list, then database_tables, "
                        + "then database_query."),
            ])
        case "ping": return Self.result(id, [:])
        case "tools/list": return Self.result(id, ["tools": tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard tools.contains(where: { $0["name"] as? String == name }) else { return Self.error(id, -32602, "Unknown tool: \(name)") }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let boxed = Content(value: [arguments])
                let content = try await Self.within(timeout(name), tool: name) { try await call(name, boxed.value[0]) }
                return Self.result(id, ["content": content, "isError": false])
            } catch {
                return Self.result(id, ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default: return Self.error(id, -32601, "Method not found: \(method)")
        }
    }

    /// Runs `work` and gives up on it after `limit`, cancelling it (the search loop checks). Work stuck in a blocking call is left behind, not waited on.
    static func within(_ limit: Duration, tool: String, _ work: @escaping @Sendable () async throws -> [[String: Any]]) async throws -> [[String: Any]] {
        let (stream, results) = AsyncStream<Result<Content, Error>>.makeStream()
        let job = Task {
            do { results.yield(.success(Content(value: try await work()))) } catch { results.yield(.failure(error)) }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            results.yield(.failure(ModelToolError("\(tool) took longer than \(limit.components.seconds) s and was stopped.")))
        }
        defer { job.cancel(); timer.cancel() }
        for await result in stream { return try result.get().value }
        throw CancellationError()
    }

    struct Content: @unchecked Sendable { let value: [[String: Any]] }

    static func text(_ text: String) -> [[String: Any]] { [["type": "text", "text": cut(text)]] }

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

    /// The file and web tools, then the machine and container tools this server has.
    var tools: [[String: Any]] { Self.tools + (machines?.tools ?? []) + (containers == nil ? [] : MCPContainerTools.tools)
        + (databases == nil ? [] : MCPDatabaseTools.tools) }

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
            tool("read_file", "Read a text file (up to 1 MB) or an image (png, jpg, gif, webp, up to 5 MB) inside a shared folder.", ["path": path], required: ["path"]),
            tool("search_folder", "Find lines containing some text (case-insensitive) in the text files under a shared folder.",
                 ["path": path, "query": "The text to find."], required: ["path", "query"]),
        ]
    }

    private func call(_ name: String, _ arguments: [String: Any]) async throws -> [[String: Any]] {
        func argument(_ key: String) throws -> String {
            guard let value = arguments[key] as? String, !value.isEmpty else { throw ModelToolError("The request has no \(key).") }
            return value
        }
        if name.hasPrefix("machine_") {
            guard let machines else { throw ModelToolError("Machine tools are off in this server.") }
            return try machines.call(name, arguments)
        }
        if MCPContainerTools.handles(name) {
            guard let containers else { throw ModelToolError("Container tools are off in this server.") }
            return try containers.call(name, arguments)
        }
        if MCPDatabaseTools.handles(name) {
            guard let databases else { throw ModelToolError("Database tools are off in this server.") }
            return try databases.call(name, arguments)
        }
        if name == "read_web_page" {
            guard let url = URL(string: try argument("url")), url.host?.isEmpty == false else { throw ModelToolError("That is not a web address.") }
            return Self.text(try await readPage(url))
        }
        let folders = folders()
        guard !folders.isEmpty else {
            throw ModelToolError("No folders are shared with agents yet. The user can add one with: noodle mcp folders add <absolute-folder>")
        }
        do {
            switch name {
            case "list_folder":
                let listing = try ModelToolFiles.list(arguments["path"] as? String ?? "", folders: folders)
                return Self.text(listing.count > 500 ? listing.text + "\n[First 500 of \(listing.count) shown.]" : listing.text)
            case "read_file":
                let path = try argument("path")
                if let image = try ModelToolFiles.image(path, folders: folders, maximum: Self.maximumImageBytes) {
                    return [["type": "image", "data": image.data.base64EncodedString(), "mimeType": image.mime]]
                }
                return Self.text(try ModelToolFiles.read(path, folders: folders).text)
            default: return Self.text(try Self.search(try argument("query"), in: try argument("path"), folders: folders))
            }
        } catch let error as ModelToolError where error.message == String(localized: "That path is outside the folders you added to this chat.") {
            throw ModelToolError("That path is outside the folders shared with agents (`noodle mcp folders list`).")
        }
    }

    // shortcut: a linear scan with file, byte and match caps; upgrade to an index if agents search big trees.
    /// Matching lines as `path:line: text`. Every file goes through `ModelToolFiles.read`, so links that leave the
    /// approved folders, binary files and files over 1 MB are skipped.
    static func search(_ query: String, in path: String, folders: [String],
                       maximumFiles: Int = 5_000, maximumBytes: Int = 200_000_000, maximumHits: Int = 200) throws -> String {
        let root = try ModelToolFiles.resolve(path, in: folders).path
        let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var hits: [String] = [], scanned = 0, bytes = 0, stopped: String?
        files: while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if Task.isCancelled { stopped = "Stopped: out of time; search a subfolder."; break }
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
