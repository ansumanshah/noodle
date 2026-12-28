import Foundation
import NoodleData

/// A server to review, never a saved login, display name, driver property or startup command.
struct ImportedDatabase: Hashable, Sendable {
    let kind: DataKind
    let host: String
    let port: Int?
    let database: String

    var title: String {
        let server = host + (port.map { ":\($0)" } ?? "")
        return "\(kind.name) · \(server)" + (database.isEmpty ? "" : "/\(database)")
    }

    func address(user: String, password: String) throws -> DataAddress {
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.port) = (kind.rawValue, host, port)
        parts.user = user
        if !password.isEmpty { parts.password = password }
        parts.path = "/" + database
        guard let text = parts.string else { throw Self.unreadable }
        let made = try DataAddress(text)
        guard made.kind == kind, made.host == host.trimmingCharacters(in: ["[", "]"]), made.user == user,
              made.password == (password.isEmpty ? nil : password) else { throw Self.unreadable }
        return made
    }

    private static let unreadable = DataRefusal(String(localized: "Choose a DataGrip dataSources.xml or DBeaver data-sources.json file with supported database addresses."))
    private static let limit = 4 << 20

    @concurrent static func read(_ file: URL) async throws -> Review {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: file) else { throw unreadable }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) else { throw unreadable }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Review {
        guard data.count <= limit else { throw unreadable }
        var review = Review()
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let connections = json["connections"] as? [String: Any] {
            for row in connections.values {
                guard let item = row as? [String: Any], let config = item["configuration"] as? [String: Any] else { review.unsupported += 1; continue }
                if let url = config["url"] as? String, !url.isEmpty { review.add(jdbc: url); continue }
                guard let driver = item["driver"] as? String ?? item["provider"] as? String,
                      let host = config["host"] as? String else { review.unsupported += 1; continue }
                let port = config["port"].map { String(describing: $0) } ?? ""
                guard port.isEmpty || Int(port) != nil else { review.unsupported += 1; continue }
                review.add(Self(driver: driver, host: host, port: Int(port), database: config["database"] as? String ?? ""))
            }
        } else {
            // Only UTF-8 project XML. Reject document types before the parser can expand entities.
            guard let xml = String(data: data, encoding: .utf8), !xml.contains("\0"), !xml.contains("<!DOCTYPE") else { throw unreadable }
            let parser = XMLParser(data: data), sources = DataGripSources()
            parser.shouldResolveExternalEntities = false
            parser.delegate = sources
            guard parser.parse(), parser.parserError == nil else { throw unreadable }
            review = sources.review
        }
        guard !review.servers.isEmpty else {
            guard let notice = review.notice else { throw unreadable }
            throw DataRefusal(notice)
        }
        review.sort()
        return review
    }

    /// Never retain a rejected address or the name someone gave it.
    struct Review: Sendable {
        private(set) var servers: [ImportedDatabase] = []
        private(set) var duplicates = 0
        private(set) var logins = 0
        fileprivate(set) var unsupported = 0

        var notice: String? {
            guard logins + duplicates + unsupported > 0 else { return nil }
            var reasons: [String] = []
            if logins > 0 { reasons.append(String(localized: "Embedded logins") + " (\(logins))") }
            if unsupported > 0 { reasons.append(String(localized: "Missing or unsupported addresses") + " (\(unsupported))") }
            if duplicates > 0 { reasons.append(String(localized: "Duplicates") + " (\(duplicates))") }
            return String(localized: "Noodle skipped these entries.") + " " + reasons.joined(separator: " · ")
        }

        fileprivate mutating func sort() {
            let count = servers.count
            servers = Set(servers).sorted { $0.title < $1.title }
            duplicates = count - servers.count
        }

        fileprivate mutating func add(_ server: ImportedDatabase?) {
            if let server { servers.append(server) } else { unsupported += 1 }
        }

        fileprivate mutating func add(jdbc: String) {
            let text = jdbc.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix("jdbc:") else { unsupported += 1; return }
            let fields = text.dropFirst(5).split(separator: ";", omittingEmptySubsequences: false)
            guard let base = fields.first, let parts = URLComponents(string: String(base)),
                  let driver = parts.scheme, let host = parts.host else { unsupported += 1; return }
            guard parts.user == nil, parts.password == nil else { logins += 1; return }
            let named = fields.dropFirst().first { $0.lowercased().hasPrefix("databasename=") }
            let database = named.map { String($0.dropFirst("databaseName=".count)) } ?? String(parts.path.dropFirst())
            add(ImportedDatabase(driver: driver, host: host, port: parts.port, database: database))
        }
    }

    private init?(driver: String, host: String, port: Int?, database: String) {
        switch driver.lowercased() {
        case "postgres", "postgresql", "postgres-jdbc": kind = .postgres
        case "mysql", "mysql8", "mariadb": kind = .mysql
        case "sqlserver", "mssql", "sqlserver_jdbc": kind = .sqlserver
        case "clickhouse": kind = .clickhouse
        default: return nil
        }
        guard !host.isEmpty, host.utf8.count <= 255, host.wholeMatch(of: /[a-zA-Z0-9._-]+|\[[0-9a-fA-F:]+\]/) != nil,
              port.map({ (1...65535).contains($0) }) ?? true, database.utf8.count <= 255,
              database.allSatisfy({ $0.isNumber || $0.isLetter || " ._-".contains($0) }),
              kind != .postgres || !database.isEmpty else { return nil }
        (self.host, self.port, self.database) = (host, port, database)
    }
}

private final class DataGripSources: NSObject, XMLParserDelegate {
    var review = ImportedDatabase.Review()
    private var missingURL = false
    private var url: String?
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "data-source" { missingURL = true }
        if name == "jdbc-url" { url = ""; missingURL = false }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { url?.append(string) }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { url?.append(String(decoding: data, as: UTF8.self)) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "data-source", missingURL { review.unsupported += 1 }
        guard name == "jdbc-url" else { return }
        if let url { review.add(jdbc: url) }
        url = nil
    }
}
