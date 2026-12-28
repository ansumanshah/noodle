import Foundation

/// RabbitMQ, through its management page's own interface. Queues, exchanges, bindings and who is connected are tables. Messages are counted and never taken out.
struct RabbitStore: DocumentStore {
    /// A queue fills and empties in seconds.
    let keptFor = Duration.seconds(5)
    let address: DataAddress
    private let http: DataHTTP

    /// Each table: where it is, what tells its rows apart, and the fields worth a column. The full answer has hundreds.
    private static let tables: [String: (path: String, fields: [[String]])] = [
        "queues": ("queues", [["name"], ["vhost"], ["type"], ["state"], ["messages"], ["messages_ready"], ["messages_unacknowledged"], ["consumers"], ["message_bytes"], ["memory"], ["durable"], ["auto_delete"], ["idle_since"],
                              ["message_stats", "publish"], ["message_stats", "deliver_get"], ["message_stats", "ack"], ["message_stats", "redeliver"]]),
        "exchanges": ("exchanges", [["name"], ["vhost"], ["type"], ["durable"], ["auto_delete"], ["internal"], ["message_stats", "publish_in"], ["message_stats", "publish_out"]]),
        "bindings": ("bindings", [["source"], ["destination"], ["destination_type"], ["routing_key"], ["vhost"]]),
        "connections": ("connections", [["name"], ["user"], ["vhost"], ["state"], ["protocol"], ["channels"], ["peer_host"], ["connected_at"], ["recv_oct"], ["send_oct"]]),
        "consumers": ("consumers", [["consumer_tag"], ["queue", "name"], ["queue", "vhost"], ["ack_required"], ["prefetch_count"], ["active"]]),
    ]

    init(_ address: DataAddress) { self.address = address; http = DataHTTP(address) }
    func close() async {}

    func canWrite() async throws -> Bool? {
        let me = try await ask("whoami")
        guard case .fields(let fields)? = me.first else { return nil }
        let tags = fields.first { $0.name == "tags" }.map { "\($0.value)" } ?? ""
        return tags.contains("administrator") ? true : nil
    }

    func collections() async throws -> [DocumentCollection] {
        try await withThrowingTaskGroup(of: DocumentCollection.self) { group in
            for name in Self.tables.keys { group.addTask { DocumentCollection(name: name, rows: try await rows(name).count) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
    }
    func sample(_ collection: DocumentCollection, _: Int) async throws -> (documents: [DocumentValue], rows: Int) { let found = try await rows(collection.name); return (found, found.count) }
    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
        try await batch(try await rows(collection.name).map { row in fields.map { row[$0.path[...]] } })
    }

    private func rows(_ name: String) async throws -> [DocumentValue] {
        guard let table = Self.tables[name] else { return [] }
        return try await ask(table.path).map { Self.row($0, table.fields) }
    }

    static func row(_ whole: DocumentValue, _ fields: [[String]]) -> DocumentValue {
        .fields(fields.map { path in
            var value = whole[path[...]]
            // The exchange everything goes to by name has none itself.
            if value == .text(""), ["name", "source"].contains(path.last) { value = .text("(default)") }
            if path == ["connected_at"], case .int(let moment) = value { value = .time(moment) }
            // `message_stats_publish` says less than `published`.
            let name = path.count == 1 ? path[0] : path[0] == "queue" ? (path[1] == "name" ? "queue" : path[1]) : ["publish": "published", "deliver_get": "delivered", "ack": "acknowledged", "redeliver": "redelivered", "publish_in": "received", "publish_out": "routed"][path[1]] ?? path[1]
            // Nothing happened yet, so the server leaves the count out.
            if path[0] == "message_stats", value == .null { value = .int(0) }
            return .init(name: name, value: value)
        })
    }

    private func ask(_ path: String) async throws -> [DocumentValue] {
        var request = try http.request("/api/\(path)", seconds: 20)
        request.setValue("Basic " + Data("\(address.user):\(address.password ?? "")".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let (status, body) = try await http.send(request)
        switch status {
        case 200: break
        case 401: throw DataRefusal(String(localized: "RabbitMQ refused this user name or password. The user also needs the tag management or monitoring."))
        case 404: throw DataRefusal(String(localized: "The management page is not turned on. Run rabbitmq-plugins enable rabbitmq_management on the server, or use an image that ends in -management."))
        default: throw DataRefusal(String(localized: "The server answered: HTTP \(status)"))
        }
        let read = try? JSONSerialization.jsonObject(with: body)
        if let list = read as? [Any] { return list.map { DocumentValue(json: $0) } }
        guard let one = read as? [String: Any] else { throw DataRefusal(String(localized: "\(address.host) did not answer like RabbitMQ.")) }
        // `tags` is a list, which has no value of its own here.
        return [DocumentValue(json: one.mapValues { ($0 as? [String])?.joined(separator: ",") ?? $0 })]
    }
}
