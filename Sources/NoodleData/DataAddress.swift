import Foundation

/// The kinds of database Noodle can ask.
public enum DataKind: String, Sendable, CaseIterable {
    case postgres, mysql, sqlite, clickhouse, sqlserver, mongodb, dynamodb, elasticsearch, redis, s3, rabbitmq

    /// How questions are written for it. The last six have no SQL: what a question needs is copied into SQLite in memory and asked there.
    public var engine: DataEngine {
        switch self {
        case .postgres: .postgres
        case .mysql: .mysql
        case .clickhouse: .clickhouse
        case .sqlserver: .sqlserver
        case .sqlite, .mongodb, .dynamodb, .elasticsearch, .redis, .s3, .rabbitmq: .sqlite
        }
    }
    public var name: String {
        switch self {
        case .mongodb: "MongoDB"
        case .dynamodb: "DynamoDB"
        case .elasticsearch: "Elasticsearch"
        case .redis: "Redis"
        case .s3: "S3"
        case .rabbitmq: "RabbitMQ"
        case .postgres, .mysql, .sqlite, .clickhouse, .sqlserver: engine.name
        }
    }
    /// Whether answers come from a copy in memory, which is a few minutes old at most.
    public var isCopied: Bool { engine == .sqlite && self != .sqlite }
}

/// Where a database is: `postgres://name:password@host:5432/database`, the same with `mysql://`, `clickhouse://`, `sqlserver://`, `mongodb://`, `elasticsearch://`, `redis://` or `dynamodb://key:secret@region`, or a SQLite file.
/// It can hold a password, so it is only ever kept in the Keychain and never printed.
public struct DataAddress: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Encryption: Equatable, Sendable {
        /// Only for a database on this Mac.
        case off
        /// Encrypted, and the server proves who it is.
        case verified
        /// Encrypted, but anyone in between could pose as the server. Only when the address asks for it.
        case unverified
    }
    var tunnel: DatabaseTunnel?
    public let kind: DataKind
    public let host: String
    public let port: Int
    public let user: String
    public let password: String?
    /// The database's name, or the path of a SQLite file.
    public let database: String
    public let encryption: Encryption
    /// The provider's own certificate, from `sslrootcert` or `ssl-ca`. With it the server is always verified.
    public let certificateFile: String?
    /// Every server of a MongoDB cluster, as `host:port`.
    let hosts: [String]
    /// Settings after the question mark, by lowercase name.
    let options: [String: String]
    /// The address as it was given.
    public let text: String

    private static let schemes: [String: DataKind] = ["postgres": .postgres, "postgresql": .postgres, "mysql": .mysql, "mariadb": .mysql,
                                                      "clickhouse": .clickhouse, "sqlserver": .sqlserver, "mssql": .sqlserver, "sqlite": .sqlite, "sqlite3": .sqlite, "file": .sqlite,
                                                      "mongodb": .mongodb, "mongodb+srv": .mongodb, "dynamodb": .dynamodb, "elasticsearch": .elasticsearch, "opensearch": .elasticsearch,
                                                      "redis": .redis, "rediss": .redis, "valkey": .redis, "valkeys": .redis, "s3": .s3, "minio": .s3, "rabbitmq": .rabbitmq, "amqp": .rabbitmq, "amqps": .rabbitmq]

    public init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let scheme = text.range(of: ":").map { text[..<$0.lowerBound].lowercased() } ?? ""
        let kind = Self.schemes[scheme]
        if kind == .sqlite || text.hasPrefix("/") || text.hasPrefix("~/") { self = try Self(file: text, scheme: kind == .sqlite ? scheme : nil); return }
        if kind == .mongodb { self = try Self(mongo: text, scheme: scheme); return }
        if kind == .dynamodb { self = try Self(dynamo: text); return }
        if kind == .redis { self = try Self(redis: text, isEncrypted: scheme.hasSuffix("ss") || scheme == "valkeys"); return }
        if kind == .s3 { self = try Self(bucket: text); return }
        if kind == .rabbitmq { self = try Self(rabbit: text, isEncrypted: scheme == "amqps"); return }
        guard let kind, let parts = URLComponents(string: text) else {
            throw DataRefusal(String(localized: "The address starts with postgres://, mysql://, mongodb:// or another kind Noodle knows, or is the path of a SQLite file. If the password has symbols such as @ or #, write them as %40 or %23."))
        }
        guard let host = parts.host, !host.isEmpty, parts.port.map({ (1...65535).contains($0) }) ?? true, let user = parts.user.flatMap({ $0.isEmpty ? nil : $0 }) ?? (kind == .clickhouse ? "default" : kind == .elasticsearch ? "" : nil) else {
            throw DataRefusal(String(localized: "The address needs a user name and a host, as in \(scheme)://name:password@host/database."))
        }
        // A slash in the password ends the host early, and the rest of the password would become the database's name.
        guard !parts.percentEncodedPath.contains("@") else {
            throw DataRefusal(String(localized: "If the password has symbols such as / or @, write them as %2F or %40."))
        }
        if kind == .sqlserver { try Self.checkLogin(user, host, parts.queryItems ?? []) }
        self.text = text
        self.kind = kind
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.user = user
        password = parts.password
        let named = parts.path.count > 1 ? String(parts.path.dropFirst()) : nil
        switch kind {
        case .mysql, .sqlserver:
            // Without a name the server says which databases it has.
            database = named ?? ""
        case .clickhouse: database = named ?? "default"
        case .elasticsearch: database = ""
        case .postgres, .sqlite, .mongodb, .dynamodb, .redis, .s3, .rabbitmq: database = named ?? user
        }
        let isLocal = Self.isLocal(self.host)
        options = Dictionary((parts.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) { $1 }
        hosts = []
        func option(_ names: String...) -> String? { parts.queryItems?.first { names.contains($0.name.lowercased()) }?.value }
        let file = option("sslrootcert", "ssl-ca").flatMap { $0.isEmpty || $0 == "system" ? nil : ($0 as NSString).expandingTildeInPath }
        if let file, !FileManager.default.isReadableFile(atPath: file) { throw DataRefusal(String(localized: "There is no certificate file at \(file).")) }
        certificateFile = file
        let mode = option("sslmode", "ssl-mode")?.lowercased().replacingOccurrences(of: "_", with: "-")
        encryption = switch mode {
        case _ where file != nil: .verified
        case "disable", "disabled": .off
        case "require", "required", "prefer", "preferred", "allow", "no-verify": isLocal && kind != .elasticsearch ? .off : .unverified
        case "verify-ca", "verify-full", "verify-identity": .verified
        default: isLocal ? .off : .verified
        }
        guard encryption != .off || isLocal else {
            throw DataRefusal(String(localized: "sslmode=disable would send the password and your data unprotected over the network. Remove it from the address."))
        }
        port = parts.port ?? (kind == .postgres ? 5432 : kind == .mysql ? 3306 : kind == .elasticsearch ? 9200 : kind == .sqlserver ? 1433 : encryption == .off ? 8123 : 8443)
    }

    /// `sqlite:///Users/me/app.db`, `file:///…` or just the path.
    private init(file text: String, scheme: String?) throws {
        var path = text
        if let scheme {
            path = String(text.dropFirst(scheme.count + 1))
            if path.hasPrefix("//") { path = String(path.dropFirst(2)) }
            path = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            path = path.removingPercentEncoding ?? path
        }
        path = (path as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw DataRefusal(String(localized: "Give the whole path of the SQLite file, as in sqlite:///Users/me/app.db.")) }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { throw DataRefusal(String(localized: "There is no file at \(path).")) }
        self.init(kind: .sqlite, text: text, host: "", port: 0, user: "", password: nil, database: path, encryption: .off)
    }

    init(kind: DataKind, text: String, host: String, port: Int, user: String, password: String?, database: String, encryption: Encryption, certificateFile: String? = nil, hosts: [String] = [], options: [String: String] = [:]) {
        self.kind = kind; self.text = text; self.host = host; self.port = port; self.user = user; self.password = password; self.database = database
        self.encryption = encryption; self.certificateFile = certificateFile; self.hosts = hosts; self.options = options
    }

    /// SQL Server also takes the login of a Windows or Microsoft account, which needs more than a name and a password.
    private static func checkLogin(_ user: String, _ host: String, _ options: [URLQueryItem]) throws {
        guard !host.contains(";") else { throw DataRefusal(String(localized: "Write the address as sqlserver://name:password@host:1433/database, without semicolons.")) }
        let isOther = options.contains { option in
            let value = option.value?.lowercased() ?? ""
            return switch option.name.lowercased().filter(\.isLetter) {
            case "authentication", "fedauth", "authenticator": !["sqlpassword", ""].contains(value)
            case "integratedsecurity", "trustedconnection": ["true", "yes", "sspi"].contains(value)
            default: false
            }
        }
        guard !isOther, !user.contains("\\") else {
            throw DataRefusal(String(localized: "Noodle signs in to SQL Server with a SQL login, a name and a password. Windows and Microsoft Entra logins do not work yet."))
        }
    }

    static func isLocal(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".localhost") }

    /// The same server and login, another database.
    public func choosing(_ name: String) throws -> DataAddress {
        guard let start = text.range(of: "://")?.upperBound else { return self }
        let parts = text[start...].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var options = parts.count > 1 ? String(parts[1]) : ""
        // The login stays where it was found: MongoDB would look beside the data now that it has a name.
        if kind == .mongodb, self.options["authsource"] == nil { options += (options.isEmpty ? "" : "&") + "authSource=" + (Self.escaped(loginDatabase)) }
        let server = parts[0].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)[0]
        var next = try DataAddress(text[..<start] + server + "/" + Self.escaped(name) + (options.isEmpty ? "" : "?" + options))
        next.tunnel = tunnel
        return next
    }
    private static func escaped(_ name: String) -> String { name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? name }

    /// Where a MongoDB login is kept: beside the data, unless the address says otherwise.
    public var loginDatabase: String { options["authsource"] ?? (database.isEmpty ? "admin" : database) }

    /// Found through DNS, as MongoDB's own hosting does.
    public var isCluster: Bool { options["srv"] != nil }
    public var hasLogin: Bool { password != nil || options["api_key"] != nil }

    public var isOnThisMac: Bool { kind == .sqlite || Self.isLocal(host) }

    /// What people call it: the database, or the kind of server where there is no name.
    public var name: String {
        switch kind {
        case .sqlite: (database as NSString).lastPathComponent
        case .postgres, .mysql, .clickhouse, .sqlserver, .mongodb, .s3: database.isEmpty ? kind.name : database
        case .redis: database.isEmpty || database == "0" ? kind.name : "\(kind.name) \(database)"
        case .dynamodb, .elasticsearch, .rabbitmq: kind.name
        }
    }

    /// Without the password.
    public var description: String {
        switch kind {
        case .sqlite: (database as NSString).lastPathComponent
        case .dynamodb, .elasticsearch, .redis, .s3, .rabbitmq: "\(kind.name) on \(host)"
        case .postgres, .mysql, .clickhouse, .sqlserver, .mongodb: "\(database.isEmpty ? kind.name : database) on \(host)"
        }
    }
    public var debugDescription: String { description }
}
