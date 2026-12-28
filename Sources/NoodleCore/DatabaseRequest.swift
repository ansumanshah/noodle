/// What `noodle database` asks `noodle-database`, as JSON on standard input. It holds the containers' settings, passwords
/// included, so it never goes into arguments, the environment, a file or a log (ADR 0049).
public struct DatabaseRequest: Codable, Sendable {
    public enum Action: String, Codable, Sendable { case list, tables, query }
    public struct Port: Codable, Sendable {
        public var inside: Int, outside: Int
        public var address: String
        public init(inside: Int, outside: Int, address: String) { self.inside = inside; self.outside = outside; self.address = address }
    }
    public struct Container: Codable, Sendable {
        public var id: String?
        public var name: String, image: String
        public var ports: [Port]
        public var environment: [String], command: [String]
        public init(name: String, image: String, ports: [Port], environment: [String], command: [String]) {
            self.name = name; self.image = image; self.ports = ports; self.environment = environment; self.command = command
        }
    }
    public var socketPath: String?
    public var action: Action
    public var containers: [Container]
    /// The container to ask. Unused by `list`.
    public var name = ""
    /// One of the server's databases, instead of the one its container was made with.
    public var database: String?
    public var sql = ""
    public var limit = 50
    public var zone = "UTC"
    /// Who asks, for the record. nil is a command.
    public var opener: DatabaseOpening.Opener?
    public init(_ action: Action, containers: [Container]) { self.action = action; self.containers = containers }
}

/// What comes back, as JSON on standard output. No password is ever in it.
public struct DatabaseReply: Codable, Sendable {
    public struct Database: Codable, Sendable, Equatable {
        public var name: String, kind: String, image: String
        public init(name: String, kind: String, image: String) { self.name = name; self.kind = kind; self.image = image }
    }
    public struct Column: Codable, Sendable, Equatable {
        public var name: String, type: String
        public init(name: String, type: String) { self.name = name; self.type = type }
    }
    public struct Table: Codable, Sendable, Equatable {
        public var name: String, rows: Int, columns: [Column]
        public init(name: String, rows: Int, columns: [Column]) { self.name = name; self.rows = rows; self.columns = columns }
    }
    public var error: String?
    public var databases: [Database] = []
    public var tables: [Table] = []
    /// The tables in words, with links between them and the values short columns hold.
    public var description = ""
    /// The language a query has to be written in, such as PostgreSQL, or SQLite for a database without SQL.
    public var language = ""
    public var columns: [String] = []
    public var rows: [[JSONValue]] = []
    /// There were more rows than asked for.
    public var hasMore = false
    public var notes: [String] = []
    public init() {}
}
