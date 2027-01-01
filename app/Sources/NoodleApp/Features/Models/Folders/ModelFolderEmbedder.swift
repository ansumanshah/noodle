import Foundation
import NoodleModels

/// Turns text into vectors. The app uses the local model server; tests use a fake.
protocol ModelFolderEmbedding: Sendable {
    /// The embedding model; an index built with another model is rebuilt.
    var model: String { get }
    func embed(_ texts: [String]) async throws -> [[Float]]
}

extension ModelFolderEmbedding {
    /// Qwen3 embedding models expect an instruction on the query side only; passages are embedded as they are.
    func embedQuery(_ question: String) async throws -> [Float] {
        let instructed = "Instruct: Given a question, find the passages that answer it\nQuery: " + question
        guard let vector = try await embed([instructed]).first else { throw ModelPromptError(String(localized: "The embedding model returned nothing.")) }
        return vector
    }
}

/// `POST /v1/embeddings` on the local model server. Requests go to 127.0.0.1 only, so nothing leaves the Mac.
struct ModelFolderServerEmbedder: ModelFolderEmbedding {
    let model: String
    let endpoint: LocalModelEndpoint

    func embed(_ texts: [String]) async throws -> [[Float]] {
        struct Body: Encodable { let model: String; let input: [String] }
        struct Reply: Decodable {
            struct Row: Decodable { let embedding: [Float]; let index: Int? }
            let data: [Row]
        }
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("embeddings"), timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(Body(model: model, input: texts))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let rows = try? JSONDecoder().decode(Reply.self, from: data).data,
              rows.count == texts.count else {
            throw ModelPromptError(String(localized: "Couldn’t index the folder. Check that the embedding model is installed and the server is running."))
        }
        return rows.enumerated().sorted { ($0.element.index ?? $0.offset) < ($1.element.index ?? $1.offset) }.map(\.element.embedding)
    }
}
