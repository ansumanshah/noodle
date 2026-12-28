import Foundation

/// S3 and everything that speaks like it: MinIO, Cloudflare R2, Backblaze. A bucket is a table and every file in it a row. Files are listed, never opened.
struct BucketStore: DocumentStore {
    /// Pages of a thousand files looked at to describe a bucket. Nothing but listing tells how many there are.
    private static let looked = 10

    let address: DataAddress
    private let http: DataHTTP

    init(_ address: DataAddress) { self.address = address; http = DataHTTP(address) }
    func close() async {}
    /// A key cannot ask for its own rights.
    func canWrite() async throws -> Bool? { nil }

    func collections() async throws -> [DocumentCollection] {
        let names = address.database.isEmpty ? try await ask("/").all("Bucket").compactMap { $0["Name"] } : [address.database]
        return try await withThrowingTaskGroup(of: DocumentCollection.self) { group in
            for name in names.prefix(DataSchema.maxTables) {
                group.addTask {
                    var count = 0, isAll = false
                    // One closed bucket must not hide the others.
                    do { (count, isAll) = try await list(name, pages: Self.looked) { _ in } } catch where address.database.isEmpty && !(error is CancellationError) { isAll = true }
                    return DocumentCollection(name: name, rows: isAll ? count : count + 1, isCounted: isAll, key: ["key"])
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
    }

    func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int) {
        var made: [DocumentValue] = []
        _ = try await list(collection.name, pages: max(1, min(count / 1000, Self.looked))) { made += $0 }
        return (made, collection.rows)
    }

    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
        let paths = fields.map { $0.path[...] }
        _ = try await list(collection.name, pages: .max) { found in try await batch(found.map { file in paths.map { file[$0] } }) }
    }

    private func list(_ bucket: String, pages: Int, _ found: ([DocumentValue]) async throws -> Void) async throws -> (count: Int, isAll: Bool) {
        var from: String?, count = 0, page = 0
        repeat {
            try Task.checkCancellation()
            var settings = ["list-type": "2", "max-keys": "1000"]
            settings["continuation-token"] = from
            let reply = try await ask("/" + DataHTTP.encoded(bucket), settings), files = reply.all("Contents").compactMap(Self.file)
            try await found(files)
            count += files.count
            page += 1
            from = reply.root["IsTruncated"] == "true" ? reply.root["NextContinuationToken"] : nil
        } while from != nil && page < pages
        return (count, from == nil)
    }

    static func file(_ said: [String: String]) -> DocumentValue? {
        guard let key = said["Key"] else { return nil }
        // An empty file with a slash at the end is how some tools draw a folder.
        if key.hasSuffix("/"), said["Size"] == "0" { return nil }
        let parts = key.split(separator: "/", omittingEmptySubsequences: false), name = parts.last.map(String.init) ?? key
        let ending = name.contains(".") ? name.split(separator: ".").last.map { $0.lowercased() } : nil
        return .fields([
            .init(name: "key", value: .text(key)), .init(name: "folder", value: .text(parts.count > 1 ? String(parts[0]) : "")),
            .init(name: "file_type", value: ending.flatMap { (1...8).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber } ? .text($0) : nil } ?? .null),
            .init(name: "bytes", value: said["Size"].flatMap { Int64($0) }.map { .int($0) } ?? .null),
            .init(name: "modified_at", value: said["LastModified"].map { .text($0) } ?? .null), .init(name: "storage_class", value: said["StorageClass"].map { .text($0) } ?? .null),
        ])
    }

    // MARK: Requests

    private func ask(_ path: String, _ settings: [String: String] = [:]) async throws -> BucketReply {
        var request = try http.request(path, settings, seconds: 20)
        let host = address.port == (address.encryption == .off ? 80 : 443) ? address.host : "\(address.host):\(address.port)"
        let signature = AWSSignature(key: address.user, secret: address.password ?? "", token: address.options["session_token"], region: address.options["region"] ?? "us-east-1", service: "s3")
        for (name, value) in signature.sign("GET", path: path, query: DataHTTP.query(settings), host: host, at: Date()) { request.setValue(value, forHTTPHeaderField: name) }
        let (status, body) = try await http.send(request), reply = BucketReply(body)
        guard status == 200, reply.isRead else { throw refusal(status, reply.root["Code"] ?? "", reply.root["Message"] ?? "HTTP \(status)") }
        return reply
    }

    private func refusal(_ status: Int, _ code: String, _ said: String) -> DataRefusal {
        switch code {
        case "InvalidAccessKeyId", "SignatureDoesNotMatch": DataRefusal(String(localized: "The server refused this access key or its secret."))
        case "ExpiredToken": DataRefusal(String(localized: "This temporary access key has expired."))
        case "AccessDenied": DataRefusal(address.database.isEmpty ? String(localized: "This access key may not list the buckets. Put the bucket's name at the end of the address.") : String(localized: "This access key may not list the files in \(address.database)."))
        case "NoSuchBucket": DataRefusal(String(localized: "There is no bucket named \(address.database)."))
        case "PermanentRedirect", "AuthorizationHeaderMalformed": DataRefusal(String(localized: "This bucket is in another region. Write that region after the @."))
        case "": DataRefusal(status == 200 ? String(localized: "\(address.host) did not answer like S3.") : String(localized: "The server answered: \(said)"))
        default: DataRefusal(String(localized: "The server answered: \(said)"))
        }
    }
}

/// The XML S3 answers with: single values at the top, and a few kinds of repeated ones.
final class BucketReply: NSObject, XMLParserDelegate {
    private(set) var root: [String: String] = [:]
    private(set) var isRead = false
    private var made: [String: [[String: String]]] = [:]
    private var path: [String] = [], text = "", item: [String: String]?
    private static let repeated: Set<String> = ["Bucket", "Contents"]

    init(_ body: Data) {
        super.init()
        let parser = XMLParser(data: body)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        isRead = parser.parse()
    }
    func all(_ name: String) -> [[String: String]] { made[name] ?? [] }

    func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?, qualifiedName _: String?, attributes _: [String: String]) {
        path.append(name)
        text = ""
        if Self.repeated.contains(name) { item = [:] }
    }
    func parser(_: XMLParser, foundCharacters found: String) { text += found }
    func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?, qualifiedName _: String?) {
        path.removeLast()
        if Self.repeated.contains(name) { if let item { made[name, default: []].append(item) }; item = nil }
        else if let parent = path.last, Self.repeated.contains(parent) { item?[name] = text }
        else if path.count == 1 { root[name] = text }
        text = ""
    }
}
