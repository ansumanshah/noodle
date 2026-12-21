import Foundation

/// Reads the figures out of a model reply as it streams by. Only counts, timings and the error's type or code are kept:
/// a server's message or body can quote the prompt back.
public struct ModelResponseReader {
    public private(set) var promptTokens: Int?
    public private(set) var outputTokens: Int?
    public private(set) var cachedTokens: Int?
    public private(set) var tokensPerSecond: Double?
    public private(set) var model: String?
    public private(set) var error: String?
    /// True once the reply carried its first generated token.
    public private(set) var sawToken = false

    private let lines: Bool
    private var buffer = Data()
    private var overflow = false
    private static let limit = 4 << 20

    public init(contentType: String) {
        let type = contentType.lowercased()
        lines = type.hasPrefix("text/event-stream") || type.hasPrefix("application/x-ndjson")
    }

    public mutating func feed(_ data: Data) {
        guard !overflow else { return }
        buffer.append(data)
        if lines {
            var start = buffer.startIndex
            while let newline = buffer[start...].firstIndex(of: 0x0A) {
                line(Data(buffer[start..<newline]))
                start = buffer.index(after: newline)
            }
            if start != buffer.startIndex { buffer = Data(buffer[start...]) }
        }
        if buffer.count > Self.limit { overflow = true; buffer = Data() }
    }

    public mutating func finish() {
        defer { buffer = Data() }
        guard !overflow, !buffer.isEmpty else { return }
        if lines { return line(buffer) }
        if let object = Self.object(buffer) { read(object) }
    }

    private mutating func line(_ data: Data) {
        var data = data
        if data.starts(with: Data("data:".utf8)) { data = Data(data.dropFirst(5)) }
        // Skip parsing the bulk of a long stream: after the first token only figures and errors matter.
        if sawToken, ["\"usage\"", "\"timings\"", "\"error\"", "eval_count"].allSatisfy({ data.range(of: Data($0.utf8)) == nil }) { return }
        guard let object = Self.object(data) else { return }
        if !sawToken { sawToken = Self.hasToken(object) }
        read(object)
    }

    private static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    private static func hasToken(_ object: [String: Any]) -> Bool {
        let type = object["type"] as? String ?? ""
        if type == "content_block_delta" || type.hasSuffix(".delta") { return true }
        if let choice = (object["choices"] as? [[String: Any]])?.first {
            if let delta = choice["delta"] as? [String: Any] {
                return ["content", "reasoning_content", "reasoning", "tool_calls"].contains { filled(delta[$0]) }
            }
            return filled(choice["text"])
        }
        return filled((object["message"] as? [String: Any])?["content"]) || filled(object["response"] as? String)
    }

    private static func filled(_ value: Any?) -> Bool {
        if let text = value as? String { return !text.isEmpty }
        return !((value as? [Any]) ?? []).isEmpty
    }

    private mutating func read(_ object: [String: Any]) {
        if let value = object["error"], !(value is NSNull) { error = Self.kind(value) }
        // The figures sit at the top, under `response` (Responses API) or under `message` (Anthropic's opening event).
        for scope in [object, object["response"] as? [String: Any], object["message"] as? [String: Any]].compactMap({ $0 }) {
            if let name = scope["model"] as? String { model = name }
            if let usage = scope["usage"] as? [String: Any] { read(usage: usage) }
        }
        if let count = object["prompt_eval_count"] as? Int { promptTokens = count }
        if let count = object["eval_count"] as? Int { outputTokens = count }
        // mlx-serve's own timings count the whole prompt, so they win over `usage`.
        if let timings = object["timings"] as? [String: Any] {
            promptTokens = timings["prompt_n"] as? Int ?? promptTokens
            cachedTokens = timings["cached_n"] as? Int ?? cachedTokens
            outputTokens = timings["predicted_n"] as? Int ?? outputTokens
            tokensPerSecond = (timings["predicted_per_second"] as? NSNumber)?.doubleValue ?? tokensPerSecond
        }
    }

    /// `error.type`, else `error.code`, and only when it reads as an identifier, never as a sentence.
    private static func kind(_ error: Any) -> String {
        let fields = error as? [String: Any]
        for value in [fields?["type"], fields?["code"]] {
            if let text = value as? String, text.wholeMatch(of: /[A-Za-z0-9_.\-]{1,64}/) != nil { return text }
            if let number = value as? Int { return String(number) }
        }
        return "error"
    }

    private mutating func read(usage: [String: Any]) {
        // Anthropic reports the reused prefix apart from `input_tokens`; OpenAI includes it in the prompt.
        let anthropic = usage["cache_read_input_tokens"] as? Int
        if let input = usage["input_tokens"] as? Int { promptTokens = input + (anthropic ?? 0) }
        promptTokens = usage["prompt_tokens"] as? Int ?? promptTokens
        outputTokens = usage["completion_tokens"] as? Int ?? usage["output_tokens"] as? Int ?? outputTokens
        let details = usage["prompt_tokens_details"] as? [String: Any] ?? usage["input_tokens_details"] as? [String: Any]
        cachedTokens = anthropic ?? details?["cached_tokens"] as? Int ?? cachedTokens
    }
}
