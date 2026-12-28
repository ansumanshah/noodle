import Foundation
import NIOHTTP1
import NoodleCore
import NoodleEngine

/// A URL capability is needed because upstream Compose injects a URL and model, but no key header.
struct ModelRunnerAccess: Codable, Sendable {
    let key: String
    let port: Int
    var prefix: String { "/model-runner/" + key }
    var connection: ModelRunnerConnection {
        .init(host: "http://host.docker.internal:\(port)" + prefix, proxy: "http://127.0.0.1:\(port)")
    }

    func target(_ uri: String, method: HTTPMethod, loopback: Bool, named: Bool = false) throws -> String {
        var path: String
        let query: String
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") {
            guard let url = URLComponents(string: uri), url.scheme == "http", url.host == "host.docker.internal",
                  url.port == port, url.user == nil, url.password == nil, url.fragment == nil else {
                throw DockerModelRunnerError(400, "Invalid Model Runner proxy target")
            }
            path = url.percentEncodedPath
            query = url.percentEncodedQuery.map { "?" + $0 } ?? ""
        } else {
            let parts = URLParts.split(uri: uri)
            path = parts.path
            query = parts.query.isEmpty ? "" : "?" + parts.query
        }
        // Docker's samples add "/chat/completions" to an address that ends in a slash.
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        // Callers of `model-runner.docker.internal` show no key. The engine decides by the container they are (ADR 0043).
        guard named || path.hasPrefix(prefix + "/") else { throw DockerModelRunnerError(401, "Model Runner key required") }
        var target = named && !path.hasPrefix(prefix + "/") ? path : String(path.dropFirst(prefix.count))
        if target.hasPrefix("/v1/") { target = "/engines" + target }
        if !loopback {
            let parts = URLParts.segments(target)
            // Docker's samples name its engine, llama.cpp. Noodle answers with the engine the model needs.
            let engines = ["/engines/v1/", "/engines/mlx/v1/", "/engines/llama.cpp/v1/"]
            let metadata = (method == .GET || method == .HEAD) && (target == "/models" || engines.contains { target.hasPrefix($0 + "models") })
            let inference = method == .POST && (target == "/anthropic/v1/messages" || engines.contains { engine in
                ["chat/completions", "completions", "embeddings", "audio/speech"].contains { target == engine + $0 }
            })
            guard metadata || inference, !parts.contains(where: { $0 == "." || $0 == ".." || $0.contains("/") }) else {
                throw DockerModelRunnerError(403, "Model management requires the local Docker socket")
            }
        }
        return target + query
    }
}
