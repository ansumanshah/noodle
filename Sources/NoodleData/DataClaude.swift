import Foundation
import NoodleCore

/// One turn of the short talk with the model: the question, and at most one correction.
public struct DataMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    public let text: String
}

/// Whatever answers with text. Tests answer themselves.
public struct DataModel: Sendable {
    public var reply: @Sendable (_ system: String, _ messages: [DataMessage]) async throws -> String
    public init(reply: @escaping @Sendable (String, [DataMessage]) async throws -> String) { self.reply = reply }

    /// The model the accuracy test measured.
    public static let claudeModel = "claude-sonnet-5-6"

    public static func claude(key: @escaping @Sendable () -> String?, session: URLSession = .shared) -> DataModel {
        DataModel { system, messages in
            guard !CompanySettings.current.isCloudAIOff else { throw CompanyRefusal.cloudAI }
            guard let key = key(), !key.isEmpty else { throw DataRefusal(String(localized: "Your Anthropic API key could not be read from the Keychain. Connect again and enter it.")) }
            let (data, response) = try await send(try request(system: system, messages: messages, key: key), session)
            return try read(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    private static func send(_ request: URLRequest, _ session: URLSession) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: request) } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw DataRefusal(String(localized: "Could not reach Claude: \(error.localizedDescription)"))
        }
    }

    static func request(system: String, messages: [DataMessage], key: String) throws -> URLRequest {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        // The tables are the same for every question, so they are cached: later questions are quicker and cost less.
        let body: JSONValue = .object([
            "model": .string(claudeModel), "max_tokens": .int(16_000), "output_config": .object(["effort": .string("medium")]),
            "system": .array([.object(["type": .string("text"), "text": .string(system), "cache_control": .object(["type": .string("ephemeral")])])]),
            "messages": .array(messages.map { .object(["role": .string($0.role.rawValue), "content": .string($0.text)]) }),
        ])
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    static func read(_ data: Data, status: Int) throws -> String {
        let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard status == 200 else {
            let said = value?["error"]?["message"]?.string ?? ""
            let problem = switch status {
            case 401: String(localized: "Anthropic did not accept this API key.")
            case 429: String(localized: "Claude is busy with your other requests. Try again in a minute.")
            case 500...: String(localized: "Claude is not available right now. Try again in a minute.")
            default: said.contains("credit balance") ? String(localized: "Your Anthropic account has no credit left.") : String(localized: "Claude answered: \(said.isEmpty ? String(status) : said)")
            }
            throw DataRefusal(problem)
        }
        if value?["stop_reason"]?.string == "refusal" { throw DataRefusal(String(localized: "Claude declined this question. Try other words.")) }
        guard case .array(let blocks) = value?["content"] else { throw DataRefusal(String(localized: "Claude's answer could not be read. Try again.")) }
        let text = blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined()
        guard !text.isEmpty else { throw DataRefusal(String(localized: "Claude's answer was empty. Try again.")) }
        return text
    }
}
