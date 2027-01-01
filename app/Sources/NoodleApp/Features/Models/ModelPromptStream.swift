import Foundation
import NoodleCore
import NoodleModels

enum ModelPromptStream {
    @MainActor
    static func send(_ prompt: String, to endpoint: LocalModelEndpoint,
                     onText: @MainActor (String) -> Void) async throws {
        try await send(messages: [.init(role: .user, content: prompt)], to: endpoint, onText: onText)
    }

    /// Streams one turn. With `runTool`, the request offers `tools`; when the model calls them they run, their results
    /// go back as `tool` messages and the request continues, at most `ModelTools.maximumRounds` times. A server that
    /// rejects `tools` gets the same request again without them. `smallerContext` restarts a model whose context did not
    /// fit with half of it, and returns false when it cannot.
    @MainActor
    static func send(messages: [LocalModelChat.Message], to endpoint: LocalModelEndpoint,
                     settings: ModelChatSettings = .init(), tools: [[String: Any]] = [],
                     runTool: (@MainActor (ModelToolRequest) async -> String)? = nil,
                     takeImages: (@MainActor () -> [String])? = nil,
                     smallerContext: (@MainActor () async -> Bool)? = nil,
                     rounds: Int = ModelTools.maximumRounds,
                     onText: @MainActor (String) -> Void,
                     onMetrics: @MainActor (ModelGenerationMetrics) -> Void = { _ in }) async throws {
        let clock = ContinuousClock()
        let start = clock.now
        var firstToken: Double?
        var prefill: Double?
        var decoder = ModelPromptDecoder()
        var chunks = 0
        var lastLive = 0.0
        // Earlier tool rounds: tokens and generation time add up; prompt, context and cache come from the current round.
        var roundStart = start
        var priorTokens = 0
        var priorSeconds = 0.0
        var priorDecodeTokens = 0
        var priorDecodeSeconds = 0.0
        func roundDecode() -> (tokens: Int, seconds: Double) {
            guard let prefill else { return (0, 0) }
            return (decoder.outputTokens ?? 0, max(0, seconds(roundStart.duration(to: clock.now)) - prefill))
        }
        func metrics() -> ModelGenerationMetrics {
            ModelGenerationMetrics(timeToFirstToken: firstToken,
                                   elapsed: priorSeconds + seconds(roundStart.duration(to: clock.now)),
                                   outputTokens: decoder.outputTokens.map { $0 + priorTokens } ?? (priorTokens > 0 ? priorTokens : nil),
                                   cachedTokens: decoder.cachedTokens, promptTokens: decoder.promptTokens, streamedChunks: chunks,
                                   contextTokens: decoder.promptTokens.map { $0 + (decoder.outputTokens ?? 0) },
                                   serverPromptPerSecond: decoder.promptPerSecond,
                                   serverDecodePerSecond: decoder.predictedPerSecond,
                                   decodeTokens: priorDecodeTokens + roundDecode().tokens,
                                   decodeSeconds: priorDecodeSeconds + roundDecode().seconds)
        }
        defer { onMetrics(metrics()) }
        let session = URLSession(configuration: sessionConfiguration())
        defer { session.invalidateAndCancel() }
        var offered = runTool == nil ? [] : tools
        var extra: [[String: Any]] = []
        var round = 0, steps = 0
        try await withTaskCancellationHandler {
            while true {
                try Task.checkCancellation()
                decoder = ModelPromptDecoder()
                roundStart = clock.now
                prefill = nil
                let request = try request(messages: messages, to: endpoint, settings: settings, extra: extra,
                                          tools: round < rounds ? offered : [])
                let (bytes, response) = try await session.bytes(for: request, delegate: ModelPromptRedirectPolicy())
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    let status = (response as? HTTPURLResponse)?.statusCode
                    let text = try await errorBody(bytes, wanted: status == 400 || status == 500 || status == 503 || !offered.isEmpty)
                    if let status, ModelMemoryRefusal.matches(status: status, body: text) {
                        // Waiting cannot make a context fit, a smaller one can. Only this round goes again, so
                        // nothing already said or done by a tool is repeated.
                        let context = ModelMemoryRefusal.matchesContext(status: status, body: text)
                        if context, steps < 4, let smallerContext, await smallerContext() { steps += 1; continue }
                        throw ModelMemoryRefusal(transient: !context && round == 0, reason: LocalModelMemoryRefusal.reason(in: text))
                    }
                    // The server may not take tools at all: ask again without them, once, before anything streamed.
                    if !offered.isEmpty, round == 0 { offered = []; continue }
                    if status == 400 { throw ModelPromptError(String(localized: "The conversation is too long for the model. Start a new chat.")) }
                    throw ModelPromptError(String(localized: "The model could not answer. Check the runner and try again."))
                }
                var said = ""
                for try await byte in bytes {
                    try Task.checkCancellation()
                    if let text = try decoder.consume(byte), !text.isEmpty {
                        let isFirstToken = firstToken == nil
                        // Clocks run from this round's request, so a user's approval wait between rounds never counts.
                        if isFirstToken { firstToken = priorSeconds + seconds(roundStart.duration(to: clock.now)) }
                        if prefill == nil { prefill = seconds(roundStart.duration(to: clock.now)) }
                        said += text
                        onText(text)
                        chunks += 1
                        let now = seconds(start.duration(to: clock.now))
                        // Live tok/s refreshes four times a second at most.
                        if isFirstToken || now - lastLive >= 0.25 { lastLive = now; onMetrics(metrics()) }
                    }
                    if decoder.isDone { break }
                }
                try Task.checkCancellation()
                if !decoder.isDone { try decoder.finish() }
                // A round that only thought (then called a tool, or hit the length limit) closes its block here.
                if let close = decoder.closeReasoning() { said += close; onText(close) }
                let calls = decoder.toolCalls
                guard let runTool, !calls.isEmpty, round < rounds, !offered.isEmpty else {
                    if decoder.finishReason == "length" { onText(Self.lengthNotice) }
                    return
                }
                round += 1
                priorTokens += decoder.outputTokens ?? 0
                priorSeconds += seconds(roundStart.duration(to: clock.now))
                let decoded = roundDecode()
                priorDecodeTokens += decoded.tokens
                priorDecodeSeconds += decoded.seconds
                extra.append(assistantMessage(said: said, calls: calls))
                for call in calls {
                    let result = await runTool(call)
                    try Task.checkCancellation()
                    extra.append(["role": "tool", "tool_call_id": call.id, "content": result])
                }
                // Tool messages carry text only; images the tools returned follow as one user message.
                if let images = takeImages?(), !images.isEmpty {
                    extra.append(imagesMessage(images))
                }
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    /// The first 4 KB of a failed response, enough to recognise a memory refusal.
    private static func errorBody(_ bytes: URLSession.AsyncBytes, wanted: Bool) async throws -> String {
        var body: [UInt8] = []
        if wanted {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 4096 { break }
            }
        }
        return String(decoding: body, as: UTF8.self)
    }

    private static func assistantMessage(said: String, calls: [ModelToolRequest]) -> [String: Any] {
        ["role": "assistant", "content": ModelReasoning(said).answer, "tool_calls": calls.map {
            ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
        }]
    }

    private static func imagesMessage(_ images: [String]) -> [String: Any] {
        ["role": "user", "content": [["type": "text", "text": "Images returned by the tool calls above:"]]
            + images.map { ["type": "image_url", "image_url": ["url": $0]] }]
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        // No 90 s whole-transfer cap: long replies stream for minutes. The request's 90 s idle timeout still applies.
        configuration.timeoutIntervalForResource = 3_600
        return configuration
    }

    static let lengthNotice = "\n\n(Reply stopped at the length limit.)"

    static func request(_ prompt: String, to endpoint: LocalModelEndpoint) throws -> URLRequest {
        try request(messages: [.init(role: .user, content: prompt)], to: endpoint)
    }

    /// Only settings the user changed are sent; everything else keeps the model and server defaults.
    /// Context length is applied by the app when it trims history, because OpenAI-compatible servers take no such field.
    static func request(messages: [LocalModelChat.Message], to endpoint: LocalModelEndpoint,
                        settings: ModelChatSettings = .init(), extra: [[String: Any]] = [],
                        tools: [[String: Any]] = []) throws -> URLRequest {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("chat/completions"), timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        let body = try LocalModelChat.body(model: endpoint.model, messages: messages, maxTokens: settings.clamped.maxTokens)
        guard var object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw ModelPromptError(String(localized: "The test request could not be prepared."))
        }
        if let temperature = settings.clamped.temperature { object["temperature"] = temperature }
        object["stream"] = true
        let profile = settings.profile.flatMap { ModelProfiles.resolve($0, in: ModelProfiles.load(root: NoodlePaths.resolve().root)) }
        // Reasoning models spend most of a short answer thinking; off unless the user or the chat's profile asks for it.
        let thinking = settings.thinking ?? profile?.thinking ?? false
        object["enable_thinking"] = thinking
        // llama-server (ADR 0025) reads the toggle only from the template arguments.
        object["chat_template_kwargs"] = ["enable_thinking": thinking]
        // Everything above is explicit; the profile fills only what is still unset (sampling, system prompt).
        if let profile { object = profile.apply(to: object) }
        object["stream_options"] = ["include_usage": true]
        // Tool rounds of this turn follow the encoded history: the assistant's calls, then each tool's result.
        if !extra.isEmpty { object["messages"] = ((object["messages"] as? [Any]) ?? []) + extra }
        if !tools.isEmpty { object["tools"] = tools }
        // Sorted keys: byte-identical history and tool schemas each turn, so the server can reuse its prompt cache.
        request.httpBody = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return request
    }

    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// Buffers incomplete SSE lines, never token text. A delta is returned as soon as its event arrives.
struct ModelPromptDecoder {
    private(set) var isDone = false
    private(set) var outputTokens: Int?
    private(set) var cachedTokens: Int?
    private(set) var promptTokens: Int?
    /// llama-server's own prompt and generation rates; mlx-serve sends none.
    private(set) var promptPerSecond: Double?
    private(set) var predictedPerSecond: Double?
    private(set) var finishReason: String?
    /// A `reasoning_content` block is open in the text handed out so far.
    private var reasoning = false
    /// Calls streamed in `delta.tool_calls`, joined by index.
    private var calls: [Int: (id: String?, name: String, arguments: String)] = [:]
    private var line: [UInt8] = []
    private var data: [String] = []
    private var eventName = ""
    private var afterCR = false
    private var eventBytes = 0

    mutating func consume(_ byte: UInt8) throws -> String? {
        guard !isDone else { return nil }
        if byte == 10, afterCR { afterCR = false; return nil }
        afterCR = byte == 13
        if byte == 10 || byte == 13 { return try finishLine() }
        eventBytes += 1
        guard eventBytes <= 1_048_576 else { throw ModelPromptError(String(localized: "The model returned an oversized response event.")) }
        line.append(byte)
        return nil
    }

    var toolCalls: [ModelToolRequest] {
        calls.sorted { $0.key < $1.key }.filter { !$0.value.name.isEmpty }.map {
            ModelToolRequest(id: $0.value.id ?? "call_\($0.key)", name: $0.value.name,
                             arguments: $0.value.arguments.isEmpty ? "{}" : $0.value.arguments)
        }
    }

    mutating func closeReasoning() -> String? {
        guard reasoning else { return nil }
        reasoning = false
        return ModelReasoning.close
    }

    /// Reasoning arrives beside the content; both leave as one string so history and views carry a single value.
    private mutating func text(reasoning thought: String?, content: String?) -> String? {
        var out = ""
        if let thought, !thought.isEmpty {
            if !reasoning { out += ModelReasoning.open; reasoning = true }
            out += thought
        }
        if let content, !content.isEmpty { out += (closeReasoning() ?? "") + content }
        return out.isEmpty ? content : out
    }

    mutating func finish() throws {
        if !line.isEmpty { _ = try finishLine() }
        if !data.isEmpty { _ = try finishEvent() }
        guard isDone else { throw ModelPromptError(String(localized: "The response ended early. Try the prompt again.")) }
    }

    private mutating func finishLine() throws -> String? {
        defer { line.removeAll(keepingCapacity: true) }
        guard !line.isEmpty else { return try finishEvent() }
        guard let value = String(bytes: line, encoding: .utf8) else {
            throw ModelPromptError(String(localized: "The model returned an unreadable response."))
        }
        if value.hasPrefix("data:") {
            var payload = value.dropFirst(5)
            if payload.first == " " { payload = payload.dropFirst() }
            data.append(String(payload))
        } else if value.hasPrefix("event:") {
            eventName = String(value.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private mutating func finishEvent() throws -> String? {
        defer { data.removeAll(keepingCapacity: true); eventName = ""; eventBytes = 0 }
        guard !data.isEmpty else { return nil }
        let payload = data.joined(separator: "\n")
        if payload.trimmingCharacters(in: .whitespaces) == "[DONE]" { isDone = true; return nil }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: Data(payload.utf8)) else {
            throw ModelPromptError(String(localized: "The model returned an unreadable response event."))
        }
        if chunk.error != nil || eventName == "error" {
            let message = chunk.error?.message ?? chunk.message ?? String(localized: "The model could not finish the response.")
            // Out of memory mid-reply: say so plainly, but never retry (the reply already started).
            if ModelMemoryRefusal.matchesMidStream(message) { throw ModelMemoryRefusal(transient: false) }
            throw ModelPromptError(message)
        }
        if let tokens = chunk.usage?.completion_tokens, tokens >= 0 { outputTokens = tokens }
        if let tokens = chunk.usage?.prompt_tokens, tokens >= 0 { promptTokens = tokens }
        if let cached = chunk.usage?.prompt_tokens_details?.cached_tokens ?? chunk.timings?.cache_n, cached >= 0 { cachedTokens = cached }
        if let rate = chunk.timings?.prompt_per_second { promptPerSecond = rate }
        if let rate = chunk.timings?.predicted_per_second { predictedPerSecond = rate }
        let choice = chunk.choices?.first(where: { ($0.index ?? 0) == 0 })
        if let reason = choice?.finish_reason { finishReason = reason }
        for (position, call) in (choice?.delta?.tool_calls ?? []).enumerated() {
            let index = call.index ?? position
            var entry = calls[index] ?? (nil, "", "")
            if let id = call.id, !id.isEmpty { entry.id = id }
            if let name = call.function?.name, entry.name.isEmpty { entry.name = name }
            entry.arguments += call.function?.arguments ?? ""
            guard entry.arguments.utf8.count <= 1_048_576 else { throw ModelPromptError(String(localized: "The model returned an oversized tool request.")) }
            calls[index] = entry
        }
        return text(reasoning: choice?.delta?.reasoning_content ?? choice?.delta?.reasoning, content: choice?.delta?.content)
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning_content: String?
                let reasoning: String?
                let tool_calls: [ModelPromptToolCallDelta]?
            }
            let index: Int?
            let delta: Delta?
            let finish_reason: String?
        }
        struct Failure: Decodable { let message: String }
        struct Usage: Decodable {
            struct Details: Decodable { let cached_tokens: Int? }
            let completion_tokens: Int?
            let prompt_tokens: Int?
            let prompt_tokens_details: Details?
        }
        let choices: [Choice]?
        let error: Failure?
        let message: String?
        struct Timings: Decodable { let cache_n: Int?; let prompt_per_second: Double?; let predicted_per_second: Double? }
        let usage: Usage?
        /// llama-server reports reused prompt tokens here.
        let timings: Timings?
    }
}

/// One streamed tool call fragment, in the OpenAI wire shape.
private struct ModelPromptToolCallDelta: Decodable {
    struct Function: Decodable { let name: String?; let arguments: String? }
    let index: Int?
    let id: String?
    let function: Function?
}

struct ModelPromptError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class ModelPromptRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
