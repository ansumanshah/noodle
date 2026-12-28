import Foundation
import Synchronization

/// DynamoDB, over its HTTP interface. A table is read with Scan, which AWS charges for by size and takes from what the table is allowed per second.
/// So it is read once, slowly where a table has a limit, and a table that is at its limit is left alone at once.
struct DynamoStore: DocumentStore {
    let address: DataAddress
    private let http: DataHTTP
    private let allowance = Allowance()

    /// What a table with a fixed capacity may still be read. AWS keeps five minutes of what an app did not use. Noodle takes half of that and half of what comes in.
    final class Allowance: Sendable {
        private struct Left { var units: Double, perSecond: Double, at: ContinuousClock.Instant }
        private let tables = Mutex<[String: Left]>([:])

        func set(_ table: String, _ perSecond: Double) {
            tables.withLock { if $0[table]?.perSecond != perSecond { $0[table] = Left(units: perSecond * 150, perSecond: perSecond, at: .now) } }
        }
        func isLimited(_ table: String) -> Bool { tables.withLock { $0[table] != nil } }
        func take(_ table: String, _ units: Double) { tables.withLock { $0[table]?.units -= units } }
        /// How long to wait before the next page.
        func wait(_ table: String, now: ContinuousClock.Instant = .now) -> Duration {
            tables.withLock { tables in
                guard var left = tables[table] else { return .zero }
                left.units = min(left.perSecond * 150, left.units + (now - left.at) / .seconds(1) * left.perSecond / 2)
                left.at = now
                tables[table] = left
                return left.units >= 0 ? .zero : .seconds(-left.units / (left.perSecond / 2))
            }
        }
    }

    /// One page, when the table has room for it.
    private func scan(_ table: String, _ body: [String: Any]) async throws -> [String: Any] {
        let wait = allowance.wait(table)
        guard wait < .seconds(20) else {
            throw DataRefusal(String(localized: "\(table) may only be read slowly, and Noodle leaves half of that to your app. This question needs more. Ask again in a few minutes, or raise the table's read capacity."))
        }
        if wait > .zero { try await Task.sleep(for: wait) }
        let page = try await ask("Scan", body.merging(["ReturnConsumedCapacity": "TOTAL"]) { $1 })
        allowance.take(table, ((page["ConsumedCapacity"] as? [String: Any])?["CapacityUnits"] as? NSNumber)?.doubleValue ?? 128)
        return page
    }

    init(_ address: DataAddress) { self.address = address; http = DataHTTP(address) }
    func close() async {}

    /// The rights of a key cannot be asked for with the key itself.
    func canWrite() async throws -> Bool? { nil }

    func collections() async throws -> [DocumentCollection] {
        var names: [String] = [], from: Any?
        repeat {
            let page = try await ask("ListTables", from.map { ["ExclusiveStartTableName": $0] } ?? [:])
            names += page["TableNames"] as? [String] ?? []
            from = page["LastEvaluatedTableName"]
        } while from != nil && names.count < 1000
        return try await withThrowingTaskGroup(of: DocumentCollection?.self) { group in
            for name in names.prefix(200) where !DataSchema.isTool(name) {
                group.addTask {
                    guard let table = try await ask("DescribeTable", ["TableName": name])["Table"] as? [String: Any] else { return nil }
                    let keys = (table["KeySchema"] as? [[String: String]] ?? []).compactMap { $0["AttributeName"] }
                    if (table["BillingModeSummary"] as? [String: Any])?["BillingMode"] as? String != "PAY_PER_REQUEST", let units = ((table["ProvisionedThroughput"] as? [String: Any])?["ReadCapacityUnits"] as? NSNumber)?.doubleValue, units > 0 {
                        allowance.set(name, units)
                    }
                    // AWS counts every six hours, so this is only near.
                    return DocumentCollection(name: name, rows: (table["ItemCount"] as? NSNumber)?.intValue ?? 0, key: keys.count == 1 ? keys : nil)
                }
            }
            return try await group.reduce(into: []) { if let found = $1 { $0.append(found) } }
        }
    }

    func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int) {
        // Items lie in the order of a hash of their key, so the first ones are as good as picked at random.
        var made: [DocumentValue] = [], from: Any?
        for _ in 0..<4 {
            var body: [String: Any] = ["TableName": collection.name, "Limit": count - made.count]
            body["ExclusiveStartKey"] = from
            let page = try await scan(collection.name, body)
            made += (page["Items"] as? [[String: Any]] ?? []).map { Self.fields($0) }
            from = page["LastEvaluatedKey"]
            if from == nil { return (made, made.count) }
            if made.count >= count { break }
        }
        // There is more, whatever AWS counted last.
        return (made, max(collection.rows, made.count + 1))
    }

    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
        // Every word gets a stand-in, because hundreds of ordinary ones, such as `name` and `status`, are reserved.
        var names: [String: String] = [:]
        let shown = fields.asked.map { path in
            path.map { part in
                let known = names.first { $0.value == part }?.key ?? "#f\(names.count)"
                names[known] = part
                return known
            }.joined(separator: ".")
        }
        let body: [String: any Sendable] = ["TableName": collection.name, "ProjectionExpression": shown.joined(separator: ", "), "ExpressionAttributeNames": names]
        let paths = fields.map { $0.path[...] }, parts = collection.rows > 10_000 && !allowance.isLimited(collection.name) ? 4 : 1
        try await withThrowingTaskGroup(of: Void.self) { group in
            for part in 0..<parts {
                group.addTask {
                    var next: [String: Any] = body
                    if parts > 1 { (next["Segment"], next["TotalSegments"]) = (part, parts) }
                    repeat {
                        try Task.checkCancellation()
                        let page = try await scan(collection.name, next)
                        try await batch((page["Items"] as? [[String: Any]] ?? []).map { item in let item = Self.fields(item); return paths.map { item[$0] } })
                        next["ExclusiveStartKey"] = page["LastEvaluatedKey"]
                    } while next["ExclusiveStartKey"] != nil
                }
            }
            try await group.waitForAll()
        }
    }

    /// `{"S": "words"}`, `{"N": "12.5"}`: every value comes with its type.
    static func fields(_ item: [String: Any]) -> DocumentValue {
        .fields(item.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: value($0.value)) })
    }
    private static func value(_ typed: Any) -> DocumentValue {
        guard let (type, value) = (typed as? [String: Any])?.first else { return .null }
        switch type {
        case "S": return (value as? String).map { .text($0) } ?? .null
        case "N": return (value as? String).flatMap { text in Int64(text).map { .int($0) } ?? Double(text).map { .double($0) } } ?? .null
        case "BOOL": return .bool((value as? NSNumber)?.boolValue ?? false)
        case "NULL": return .null
        case "M": return (value as? [String: Any]).map(fields) ?? .null
        default: return .other
        }
    }

    // MARK: Requests

    private func ask(_ action: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = try http.request("/", seconds: 20)
        let content = try JSONSerialization.data(withJSONObject: body)
        (request.httpMethod, request.httpBody) = ("POST", content)
        for (name, value) in signed(content, target: "DynamoDB_20120810.\(action)", at: Date()) { request.setValue(value, forHTTPHeaderField: name) }
        let (status, reply) = try await http.send(request)
        let read = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        if status == 200 {
            // Taken for an empty page, it would end the table early.
            guard let read else { throw DataRefusal(String(localized: "\(address.host) did not answer like DynamoDB.")) }
            return read
        }
        let said = read ?? [:]
        throw refusal((said["__type"] as? String ?? "").split(separator: "#").last.map(String.init) ?? "", said["message"] as? String ?? said["Message"] as? String ?? "HTTP \(status)")
    }

    func signed(_ body: Data, target: String, at date: Date) -> [String: String] {
        AWSSignature(key: address.user, secret: address.password ?? "", token: address.options["session_token"], region: address.options["region"] ?? "us-east-1", service: "dynamodb")
            .sign("POST", host: address.port == 443 ? address.host : "\(address.host):\(address.port)", headers: ["content-type": "application/x-amz-json-1.0", "x-amz-target": target], body: body, at: date)
    }

    private func refusal(_ type: String, _ said: String) -> DataRefusal {
        switch type {
        case "UnrecognizedClientException", "InvalidSignatureException", "IncompleteSignatureException", "MissingAuthenticationTokenException", "InvalidClientTokenId":
            DataRefusal(String(localized: "AWS refused this access key or its secret."))
        case "ExpiredTokenException": DataRefusal(String(localized: "This temporary access key has expired."))
        case "AccessDeniedException": DataRefusal(String(localized: "This access key may not do that: \(said)"))
        case "ProvisionedThroughputExceededException", "ThrottlingException", "RequestLimitExceeded":
            DataRefusal(String(localized: "The table is at the limit of what it may read per second, so Noodle stopped. Try again at a quieter time."))
        default: DataRefusal(String(localized: "The database answered: \(said)"))
        }
    }
}
