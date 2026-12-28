import Foundation

/// One JSON message per line, both ways: MCP's stdio transport.
protocol MCPTransport: Sendable {
    func send(_ line: Data) async throws
    /// The next line, or nil when the server is gone.
    func receive() async throws -> Data?
    func close() async
}

struct MCPToolResult: Equatable, Sendable {
    var text: String
    var image: Data?
    var isError = false
}

/// The client side of one MCP server: introduces itself, lists tools and calls them. Requests may overlap.
actor MCPConnection {
    /// Newest first. A server answers with the version it speaks.
    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let maximumTools = 200

    private let transport: any MCPTransport
    private var reader: Task<Void, Never>?
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var nextID = 1
    private var ended: ToolServerProblem?
    private var announcing = false
    /// Runs when the server says its tools changed, and when it goes away on its own.
    private let onToolsChanged: @Sendable () -> Void
    private let onEnd: @Sendable () -> Void

    init(_ transport: any MCPTransport, onToolsChanged: @escaping @Sendable () -> Void = {}, onEnd: @escaping @Sendable () -> Void = {}) {
        self.transport = transport
        self.onToolsChanged = onToolsChanged
        self.onEnd = onEnd
    }

    /// The handshake. `timeout` covers a server that starts slowly.
    func open(version: String, timeout: Duration) async throws {
        reader = Task { [weak self, transport] in
            while !Task.isCancelled, let line = try? await transport.receive() { await self?.handle(line) }
            await self?.finish()
        }
        let result = try await request("initialize", [
            "protocolVersion": Self.versions[0], "capabilities": [String: Any](),
            "clientInfo": ["name": "Noodle", "version": version],
        ], timeout: timeout)
        guard let spoken = result["protocolVersion"] as? String, Self.versions.contains(spoken) else {
            throw ToolServerProblem(String(localized: "The server speaks a version of MCP that Noodle does not know (\((result["protocolVersion"] as? String) ?? "?"))."))
        }
        try await send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    func tools(timeout: Duration = .seconds(20)) async throws -> [ToolServer.Tool] {
        var found: [ToolServer.Tool] = [], cursor: String?, pages = 0
        repeat {
            pages += 1
            let page = try await request("tools/list", cursor.map { ["cursor": $0] } ?? [:], timeout: timeout)
            for case let tool as [String: Any] in page["tools"] as? [Any] ?? [] {
                guard let name = tool["name"] as? String, !name.isEmpty else { continue }
                var schema = tool["inputSchema"] as? [String: Any] ?? [:]
                schema["$schema"] = nil
                if schema["type"] == nil { schema["type"] = "object" }
                if schema["properties"] == nil { schema["properties"] = [String: Any]() }
                let json = try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys, .withoutEscapingSlashes])
                found.append(.init(name: name, description: tool["description"] as? String ?? tool["title"] as? String ?? "",
                                   schema: String(decoding: json, as: UTF8.self)))
            }
            cursor = page["nextCursor"] as? String
        } while cursor?.isEmpty == false && found.count < Self.maximumTools && pages < Self.maximumTools
        return Array(found.prefix(Self.maximumTools))
    }

    /// `arguments` is the model's JSON.
    func call(_ tool: String, arguments: String, timeout: Duration) async throws -> MCPToolResult {
        let object = arguments.isEmpty ? [:] : try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any]
        guard let object else { throw ToolServerProblem(String(localized: "The model sent the request with arguments that are not JSON.")) }
        return Self.result(try await request("tools/call", ["name": tool, "arguments": object], timeout: timeout))
    }

    static func result(_ object: [String: Any]) -> MCPToolResult {
        var texts: [String] = [], result = MCPToolResult(text: "")
        for case let item as [String: Any] in object["content"] as? [Any] ?? [] {
            switch item["type"] as? String {
            case "text": texts.append(item["text"] as? String ?? "")
            case "image":
                if result.image == nil { result.image = (item["data"] as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) } }
            case "resource":
                let resource = item["resource"] as? [String: Any]
                texts.append(resource?["text"] as? String ?? "[\(resource?["uri"] as? String ?? "file")]")
            case "resource_link": texts.append("[\(item["name"] as? String ?? "")](\(item["uri"] as? String ?? ""))")
            case let other: texts.append("[\(other ?? "unknown") content]")
            }
        }
        if texts.isEmpty, result.image == nil, let structured = object["structuredContent"] as? [String: Any],
           let json = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys, .withoutEscapingSlashes]) {
            texts.append(String(decoding: json, as: UTF8.self))
        }
        result.text = texts.joined(separator: "\n")
        result.isError = object["isError"] as? Bool ?? false
        return result
    }

    func close() async {
        reader?.cancel()
        await transport.close()
        finish()
    }

    // MARK: - Messages

    private func request(_ method: String, _ params: [String: Any], timeout: Duration) async throws -> sending [String: Any] {
        if let ended { throw ended }
        let id = nextID
        nextID += 1
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params],
                                              options: .withoutEscapingSlashes)
        let deadline = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.give(up: id, ToolServerProblem(String(localized: "The server did not answer within \(Int(timeout.components.seconds)) seconds.")))
        }
        defer { deadline.cancel() }
        let answer = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                waiting[id] = continuation
                Task { do { try await transport.send(line) } catch { fail(id, error) } }
            }
        } onCancel: {
            Task { await self.give(up: id, CancellationError()) }
        }
        return (try? JSONSerialization.jsonObject(with: answer) as? [String: Any]) ?? [:]
    }

    private func fail(_ id: Int, _ error: Error) { waiting.removeValue(forKey: id)?.resume(throwing: error) }

    /// Stops waiting and tells the server, so it can stop working.
    private func give(up id: Int, _ error: Error) async {
        guard waiting[id] != nil else { return }
        fail(id, error)
        try? await send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": id]])
    }

    private func send(_ message: [String: Any]) async throws {
        try await transport.send(try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes))
    }

    /// Anything that is not a message is skipped: servers print banners on stdout although they should not.
    private func handle(_ line: Data) async {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        let method = message["method"] as? String
        if method == nil, let id = message["id"] as? Int {
            if let error = message["error"] as? [String: Any] {
                fail(id, ToolServerProblem(error["message"] as? String ?? String(localized: "The server refused the request.")))
            } else if let result = message["result"], let data = try? JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed) {
                waiting.removeValue(forKey: id)?.resume(returning: data)
            }
        } else if let method, let id = message["id"] {
            // Noodle offers servers nothing back: no files, no sampling. A ping gets its empty answer.
            let answer: [String: Any] = method == "ping" ? ["result": [String: Any]()] : ["error": ["code": -32601, "message": "Method not found"]]
            try? await send(["jsonrpc": "2.0", "id": id].merging(answer) { $1 })
        } else if method == "notifications/tools/list_changed" { announceChange() }
    }

    /// At most one reading of the list a second, however often the server says it changed.
    private func announceChange() {
        guard !announcing else { return }
        announcing = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            announcing = false
            if ended == nil { onToolsChanged() }
        }
    }

    var isEnded: Bool { ended != nil }

    private func finish() {
        guard ended == nil else { return }
        let problem = ToolServerProblem(String(localized: "The server stopped."))
        ended = problem
        for id in waiting.keys { fail(id, problem) }
        onEnd()
    }
}
