import Foundation

/// Elasticsearch and OpenSearch, over HTTP.
struct ElasticStore: DocumentStore {
    let address: DataAddress
    private let http: DataHTTP
    /// The most either gives at once unless it was set up otherwise.
    private static let page = 10_000

    init(_ address: DataAddress) { self.address = address; http = DataHTTP(address) }
    func close() async {}

    func collections() async throws -> [DocumentCollection] {
        let found = try await ask("GET", "/_resolve/index/*")
        let indices = (found["indices"] as? [[String: Any]] ?? []).filter { $0["data_stream"] == nil && ($0["attributes"] as? [String])?.contains("closed") != true }
        let names = (indices + (found["data_streams"] as? [[String: Any]] ?? [])).compactMap { $0["name"] as? String }.filter { name in
            // What the server keeps about itself: OpenSearch writes a log of requests and a list of slow ones beside the app's own.
            ![".", "security-auditlog-", "top_queries-"].contains(where: name.hasPrefix)
        }
        return try await withThrowingTaskGroup(of: DocumentCollection.self) { group in
            for name in names.prefix(500) {
                group.addTask { DocumentCollection(name: name, rows: (try await ask("GET", "/\(Self.path(name))/_count")["count"] as? NSNumber)?.intValue ?? 0, key: ["_id"]) }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
    }

    func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int) {
        // An index too big to be copied is not worth the work of picking at random.
        let all: [String: Any] = ["match_all": [String: String]()]
        let picked = collection.rows > DocumentReader.mostRows ? all : ["function_score": ["query": all, "random_score": [String: String]()] as [String: Any]]
        // A few first, to see how big they are: a server makes the whole reply in its memory.
        var found: [String: DocumentValue] = [:], total = collection.rows, size = 100
        for _ in 0..<2 {
            let reply = try await search(collection, ["size": size, "query": picked, "track_total_hits": true], [:]), given = Self.hits(reply), hits = given.map(Self.document)
            for (hit, document) in zip(given, hits) { found["\(hit["_index"] ?? "")/\(hit["_id"] ?? "")"] = document }
            total = (((reply["hits"] as? [String: Any])?["total"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? total
            guard hits.count == size, !hits.isEmpty else { break }
            size = min(count, Self.page, max(100, (32 << 20) * hits.count / max(1, hits.reduce(0) { $0 + $1.size })))
        }
        return (Array(found.values), total)
    }

    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
        let paths = fields.map { $0.path[...] }, asked = fields.map { $0.path.joined(separator: ".") }.filter { $0 != "_id" }
        let shown: Any = asked.isEmpty ? false : asked
        var reply = try await search(collection, ["size": Self.page, "sort": ["_doc"], "_source": shown], ["scroll": "1m"])
        while true {
            let hits = Self.hits(reply)
            let scroll = reply["_scroll_id"] as? String
            do {
                try Task.checkCancellation()
                if !hits.isEmpty { try await batch(hits.map { hit in let document = Self.document(hit); return paths.map { document[$0] } }) }
                guard hits.count == Self.page, let scroll else { await end(scroll); return }
                reply = try await whole(ask("POST", "/_search/scroll", ["scroll": "1m", "scroll_id": scroll]))
            } catch { await end(scroll); throw error }
        }
    }

    /// The server holds a view of the index open until it is told, or a minute has passed.
    private func end(_ scroll: String?) async {
        guard let scroll else { return }
        await Task { _ = try? await ask("DELETE", "/_search/scroll", ["scroll_id": scroll]) }.value
    }

    private func search(_ collection: DocumentCollection, _ body: [String: Any], _ settings: [String: String]) async throws -> [String: Any] {
        try await whole(ask("POST", "/\(Self.path(collection.name))/_search", body, settings.merging(["allow_partial_search_results": "false"]) { $1 }))
    }

    /// A part of the index that did not answer would make every number too small.
    private func whole(_ reply: [String: Any]) throws -> [String: Any] {
        let failed = ((reply["_shards"] as? [String: Any])?["failed"] as? NSNumber)?.intValue ?? 0
        guard failed == 0, (reply["timed_out"] as? Bool) != true else { throw DataRefusal(String(localized: "Only a part of the index answered, so the numbers would be wrong. Try again.")) }
        return reply
    }

    private static func hits(_ reply: [String: Any]) -> [[String: Any]] { (reply["hits"] as? [String: Any])?["hits"] as? [[String: Any]] ?? [] }

    /// The fields as they were stored, and the id beside them. `user.name` can be one field with a dot or one inside another; both are read as the second.
    static func document(_ hit: [String: Any]) -> DocumentValue {
        var source = hit["_source"] as? [String: Any] ?? [:]
        for (name, value) in source where name.contains(".") {
            var parts = name.split(separator: ".").map(String.init), made = value
            guard let first = parts.first else { continue }
            parts.removeFirst()
            for part in parts.reversed() { made = [part: made] }
            source[name] = nil
            source[first] = joined(source[first], made)
        }
        source["_id"] = hit["_id"]
        return DocumentValue(json: source)
    }
    private static func joined(_ a: Any?, _ b: Any) -> Any {
        guard let a = a as? [String: Any], let b = b as? [String: Any] else { return a ?? b }
        return a.merging(b) { joined($0, $1) }
    }

    func canWrite() async throws -> Bool? {
        // Without a login the server asks nobody who they are.
        guard !address.user.isEmpty || address.options["api_key"] != nil else { return true }
        let asked: [String: Any] = ["index": [["names": ["*"], "privileges": ["write"]] as [String: Any]]]
        guard let reply = try? await ask("POST", "/_security/user/_has_privileges", asked), let all = (reply["index"] as? [String: Any])?["*"] as? [String: Any] else { return nil }
        return all["write"] as? Bool
    }

    // MARK: Requests

    private static func path(_ name: String) -> String { name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? name }

    private func ask(_ method: String, _ path: String, _ body: [String: Any]? = nil, _ settings: [String: String] = [:]) async throws -> [String: Any] {
        var request = try http.request(path, settings, seconds: 20)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let key = address.options["api_key"] {
            request.setValue("ApiKey \(key)", forHTTPHeaderField: "Authorization")
        } else if !address.user.isEmpty {
            request.setValue("Basic \(Data("\(address.user):\(address.password ?? "")".utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        let (status, reply) = try await http.send(request)
        let said = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        guard status != 200 else {
            guard let said else { throw DataRefusal(String(localized: "\(address.host) did not answer like Elasticsearch.")) }
            return said
        }
        let reason = (said?["error"] as? [String: Any])?["reason"] as? String ?? "HTTP \(status)"
        switch status {
        case 401: throw DataRefusal(address.user.isEmpty && address.options["api_key"] == nil ? String(localized: "The database asks for a password, and the address has none.") : String(localized: "The database refused this user name or password."))
        case 403: throw DataRefusal(String(localized: "This login may not read that table: \(reason)"))
        default: throw DataRefusal(String(localized: "The database answered: \(reason)"))
        }
    }
}
