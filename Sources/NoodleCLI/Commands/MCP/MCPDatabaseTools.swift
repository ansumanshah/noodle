import Foundation
import NoodleCore
import NoodleModels

/// `database_*` MCP tools (ADR 0049), served only by `noodle mcp --databases`. They read, and only databases in containers
/// running in Noodle.
struct MCPDatabaseTools: Sendable {
    let client: DatabaseClient

    static func handles(_ name: String) -> Bool { name.hasPrefix("database_") }

    static var tools: [[String: Any]] {
        let name: [String: Any] = ["type": "string", "description": "Name as database_list gave it."]
        let database: [String: Any] = ["type": "string", "description": "One of the server's databases, when it has several."]
        func tool(_ tool: String, _ description: String, _ properties: [String: Any], required: [String] = []) -> [String: Any] {
            ["name": tool, "description": description, "annotations": ["readOnlyHint": true, "destructiveHint": false],
             "inputSchema": ["type": "object", "required": required, "properties": properties, "additionalProperties": false]]
        }
        return [
            tool("database_list", "List the databases running in Noodle's containers, with their kind: Postgres, MySQL and MariaDB, ClickHouse, MongoDB, "
                 + "Elasticsearch, Redis, S3 or RabbitMQ. No address or password is needed for the other tools.", [:]),
            tool("database_tables", "Describe a database: tables, columns, links between them, and the values short columns hold. "
                 + "Says which SQL to write queries in. Call it before database_query.", ["name": name, "database": database], required: ["name"]),
            tool("database_query", "Run one SELECT and return its rows. Nothing can be changed. Databases without SQL, such as Redis and MongoDB, "
                 + "are asked in SQLite with the tables from database_tables. Count and group in SQL instead of reading many rows.",
                 ["name": name, "database": database, "sql": ["type": "string", "description": "One SELECT statement."],
                  "limit": ["type": "integer", "description": "Most rows to return (default 50, at most 1000)."]], required: ["name", "sql"]),
        ]
    }

    func call(_ name: String, _ arguments: [String: Any]) throws -> [[String: Any]] {
        let schema = Self.tools.first { $0["name"] as? String == name }?["inputSchema"] as? [String: Any]
        let allowed = Set((schema?["properties"] as? [String: Any] ?? [:]).keys)
        let unknown = arguments.keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else { throw ModelToolError("\(name) has no argument \(unknown.joined(separator: ", ")).") }
        func text(_ key: String) throws -> String? {
            guard let value = arguments[key] else { return nil }
            guard let value = value as? String, !value.isEmpty else { throw ModelToolError("\(key) must be text.") }
            return value
        }
        func needed(_ key: String) throws -> String {
            guard let value = try text(key) else { throw ModelToolError("The request has no \(key).") }
            return value
        }
        switch name {
        case "database_list": return MCPServer.text(DatabaseText.list(try client.ask(.list)))
        case "database_tables":
            let (target, database) = (try needed("name"), try text("database"))
            return MCPServer.text(DatabaseText.tables(try client.ask(.tables) { $0.name = target; $0.database = database }))
        default:
            let (target, sql, database) = (try needed("name"), try needed("sql"), try text("database"))
            var limit = 50
            if let value = arguments["limit"] {
                guard let number = value as? Int, CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID(), (1...1_000).contains(number) else {
                    throw ModelToolError("limit must be a whole number from 1 to 1000.")
                }
                limit = number
            }
            let rows = limit
            return MCPServer.text(DatabaseText.rows(try client.ask(.query) { ($0.name, $0.sql, $0.limit, $0.database) = (target, sql, rows, database) }, cell: 500))
        }
    }
}
