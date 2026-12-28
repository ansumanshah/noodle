import Foundation

/// A database running in Noodle on this Mac. Its address comes from the container, so nobody has to find or paste it.
public struct DataNearby: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let image: String
    /// Holds the password. Never shown or logged.
    public let address: String

    public init(id: String, name: String, image: String, address: String) { self.id = id; self.name = name; self.image = image; self.address = address }

    public static let ports: [Int: DataKind] = [5432: .postgres, 3306: .mysql, 1433: .sqlserver, 8123: .clickhouse, 27017: .mongodb, 9200: .elasticsearch, 6379: .redis, 7070: .s3, 9000: .s3, 15672: .rabbitmq]

    /// Published on another address of this Mac, the same port on 127.0.0.1 can be a different database.
    public static func isHere(_ ip: String?) -> Bool { ["", "0.0.0.0", "127.0.0.1"].contains(ip ?? "") }

    /// From the settings the official images and Bitnami's are started with. Nil when those do not say how to sign in, such as a password kept in a file.
    public static func address(_ environment: [String], _ kind: DataKind = .postgres, port: Int, inside: Int? = nil, command: [String] = []) -> String? {
        let values = Dictionary(environment.compactMap { line in line.firstIndex(of: "=").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) } }) { $1 }
        func value(_ names: String...) -> String? { names.lazy.compactMap { values[$0] }.first { !$0.isEmpty } }
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.port) = (kind.rawValue, "127.0.0.1", port)
        switch kind {
        case .postgres:
            let user = value("POSTGRES_USER", "POSTGRESQL_USERNAME") ?? "postgres"
            (parts.user, parts.password) = (user, value("POSTGRES_PASSWORD", "POSTGRESQL_PASSWORD"))
            if parts.password == nil, value("POSTGRES_PASSWORD_FILE", "POSTGRESQL_PASSWORD_FILE") != nil { return nil }
            parts.path = "/" + (value("POSTGRES_DB", "POSTGRESQL_DATABASE") ?? user)
        case .mysql:
            // Started without a database, it can still have been given some later.
            parts.path = "/" + (value("MARIADB_DATABASE", "MYSQL_DATABASE") ?? "")
            if let user = value("MARIADB_USER", "MYSQL_USER"), let password = value("MARIADB_PASSWORD", "MYSQL_PASSWORD") {
                (parts.user, parts.password) = (user, password)
            } else if let password = value("MARIADB_ROOT_PASSWORD", "MYSQL_ROOT_PASSWORD") {
                (parts.user, parts.password) = ("root", password)
            } else if value("MARIADB_ALLOW_EMPTY_ROOT_PASSWORD", "MARIADB_ALLOW_EMPTY_PASSWORD", "MYSQL_ALLOW_EMPTY_PASSWORD", "ALLOW_EMPTY_PASSWORD") != nil {
                parts.user = "root"
            } else { return nil }
        case .clickhouse:
            // Without a password of its own the image lets nobody in from outside.
            guard let password = value("CLICKHOUSE_PASSWORD", "CLICKHOUSE_ADMIN_PASSWORD") else { return nil }
            (parts.user, parts.password) = (value("CLICKHOUSE_USER", "CLICKHOUSE_ADMIN_USER") ?? "default", password)
            parts.path = "/" + (value("CLICKHOUSE_DB") ?? "default")
        case .sqlserver:
            guard let password = value("MSSQL_SA_PASSWORD", "SA_PASSWORD") else { return nil }
            (parts.user, parts.password) = ("sa", password)
        case .mongodb:
            parts.path = "/" + (value("MONGO_INITDB_DATABASE", "MONGODB_DATABASE") ?? "")
            if let user = value("MONGO_INITDB_ROOT_USERNAME", "MONGODB_ROOT_USER") ?? (value("MONGODB_ROOT_PASSWORD") == nil ? nil : "root") {
                guard let password = value("MONGO_INITDB_ROOT_PASSWORD", "MONGODB_ROOT_PASSWORD") else { return nil }
                (parts.user, parts.password) = (user, password)
                parts.queryItems = [URLQueryItem(name: "authSource", value: "admin")]
            } else if value("MONGO_INITDB_ROOT_USERNAME_FILE", "MONGO_INITDB_ROOT_PASSWORD_FILE") != nil { return nil }
        case .elasticsearch:
            if value("xpack.security.enabled") == "false" || value("DISABLE_SECURITY_PLUGIN") == "true" { break }
            // A certificate the server made for itself, on this Mac only.
            let isPlain = value("xpack.security.http.ssl.enabled") == "false"
            if let password = value("ELASTIC_PASSWORD") { (parts.user, parts.password) = ("elastic", password) }
            else if let password = value("OPENSEARCH_INITIAL_ADMIN_PASSWORD") { (parts.user, parts.password) = ("admin", password) }
            else { return nil }
            if !isPlain { parts.queryItems = [URLQueryItem(name: "sslmode", value: "require")] }
        case .redis:
            // The official images take the password as a word of the command.
            let words = command.flatMap { $0.split(separator: " ").map(String.init) } + (value("REDIS_ARGS", "VALKEY_EXTRA_FLAGS") ?? "").split(separator: " ").map(String.init)
            if let at = words.firstIndex(of: "--requirepass") {
                guard let password = words.dropFirst(at + 1).first, !password.hasPrefix("$") else { return nil }
                (parts.user, parts.password) = ("", password)
            } else if let password = value("REDIS_PASSWORD", "VALKEY_PASSWORD") { (parts.user, parts.password) = ("", password) }
            else if value("REDIS_PASSWORD_FILE", "VALKEY_PASSWORD_FILE") != nil { return nil }
        case .s3:
            if inside == 7070 {
                guard value("VGW_BACKEND") != nil, let key = value("ROOT_ACCESS_KEY"), let secret = value("ROOT_SECRET_KEY") else { return nil }
                (parts.user, parts.password) = (key, secret)
                break
            }
            let isMinIO = command.contains { $0 == "minio" || $0.hasSuffix("/minio") }
            guard let user = value("MINIO_ROOT_USER", "MINIO_ACCESS_KEY", "RUSTFS_ACCESS_KEY") ?? (isMinIO ? "minioadmin" : nil) else { return nil }
            if value("MINIO_ROOT_PASSWORD_FILE") != nil { return nil }
            (parts.user, parts.password) = (user, value("MINIO_ROOT_PASSWORD", "MINIO_SECRET_KEY", "RUSTFS_SECRET_KEY") ?? "minioadmin")
        case .rabbitmq: (parts.user, parts.password) = (value("RABBITMQ_DEFAULT_USER", "RABBITMQ_USERNAME") ?? "guest", value("RABBITMQ_DEFAULT_PASS", "RABBITMQ_PASSWORD") ?? "guest")
        case .sqlite, .dynamodb: return nil
        }
        return parts.string
    }
}
