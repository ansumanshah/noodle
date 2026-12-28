import Foundation
import NoodleCore

private let databaseUsage = """
usage: noodle database list [--json]
       noodle database tables NAME [--database DB] [--json]
       noodle database query NAME "SELECT ..." [--database DB] [--limit N] [--json]
       noodle database history [--limit N] [--json]
"""

/// `noodle database` (ADR 0049): read what a database running in Noodle holds, without a client or its password.
func cmdDatabase(_ args: [String]) {
    let client = DatabaseClient(engine: ContainerEngine(socketPath: socketPath))
    do {
        let rest = Array(args.dropFirst())
        switch args.first {
        case "list":
            let parsed = try ContainerArguments(rest, switches: ["--json"])
            guard parsed.positionals.isEmpty, parsed.command.isEmpty else { throw CLIError.usage(databaseUsage) }
            let reply = try client.ask(.list)
            if parsed.has("--json") { out(try databaseLine(DatabaseList(databases: reply.databases))) } else { out(DatabaseText.list(reply)) }
        case "tables":
            let parsed = try ContainerArguments(rest, valued: ["--database"], switches: ["--json"])
            guard parsed.positionals.count == 1, parsed.command.isEmpty else { throw CLIError.usage(databaseUsage) }
            let reply = try client.ask(.tables) { $0.name = parsed.positionals[0]; $0.database = parsed.values("--database").last }
            if parsed.has("--json") {
                out(try databaseLine(DatabaseTables(language: reply.language, tables: reply.tables, notes: reply.notes)))
            } else { out(DatabaseText.tables(reply)) }
        case "query":
            let parsed = try ContainerArguments(rest, valued: ["--database", "--limit"], switches: ["--json"])
            guard parsed.positionals.count == 2, parsed.command.isEmpty else { throw CLIError.usage(databaseUsage) }
            let limit = try parsed.number("--limit", minimum: 1) ?? 50
            guard limit <= 1_000 else { throw CLIError.usage("--limit takes a whole number from 1 to 1000") }
            let reply = try client.ask(.query) {
                ($0.name, $0.sql, $0.limit, $0.database) = (parsed.positionals[0], parsed.positionals[1], limit, parsed.values("--database").last)
            }
            if parsed.has("--json") {
                out(try databaseLine(DatabaseRows(columns: reply.columns, rows: reply.rows, hasMore: reply.hasMore, notes: reply.notes)))
            } else { out(DatabaseText.rows(reply)) }
        case "history":
            let parsed = try ContainerArguments(rest, valued: ["--limit"], switches: ["--json"])
            guard parsed.positionals.isEmpty, parsed.command.isEmpty else { throw CLIError.usage(databaseUsage) }
            let openings = DatabaseRecord.live.latest(try parsed.number("--limit", minimum: 1) ?? 50)
            if parsed.has("--json") { out(try databaseLine(DatabaseHistory(openings: openings))) } else { out(DatabaseText.history(openings)) }
        default: usageDie(databaseUsage)
        }
    } catch { die(error) }
}

private struct DatabaseHistory: Encodable { var schemaVersion = 1; let openings: [DatabaseOpening] }
private struct DatabaseList: Encodable { var schemaVersion = 1; let databases: [DatabaseReply.Database] }
private struct DatabaseTables: Encodable { var schemaVersion = 1; let language: String, tables: [DatabaseReply.Table], notes: [String] }
private struct DatabaseRows: Encodable { var schemaVersion = 1; let columns: [String], rows: [[JSONValue]], hasMore: Bool, notes: [String] }

private func databaseLine(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

/// Answers as text, for a terminal and for an agent.
enum DatabaseText {
    static func list(_ reply: DatabaseReply) -> String {
        reply.databases.isEmpty ? "No databases are running in Noodle." : reply.databases.map { "\($0.name)  \($0.kind)  \($0.image)" }.joined(separator: "\n")
    }

    static func history(_ openings: [DatabaseOpening]) -> String {
        openings.isEmpty ? "No database was opened yet." : openings.map { opening in
            let place = [opening.database, opening.host].filter { !$0.isEmpty }.map { short($0, 100) }.joined(separator: " on ")
            return "\(opening.time.formatted(.iso8601))  \(opening.by.rawValue)  \(opening.kind)  \(place)" + (opening.allowed ? "" : "  not allowed by your company")
        }.joined(separator: "\n")
    }

    static func tables(_ reply: DatabaseReply) -> String {
        ([reply.description, "", "Write queries in \(reply.language)."] + reply.notes).joined(separator: "\n")
    }

    /// Columns line up. One cell shows at most `cell` characters on one line.
    static func rows(_ reply: DatabaseReply, cell: Int = 60) -> String {
        guard !reply.rows.isEmpty else { return (["No rows."] + reply.notes).joined(separator: "\n") }
        let lines = [reply.columns] + reply.rows.map { $0.map(text) }
        let cut = lines.map { $0.map { short($0, cell) } }
        let widths = reply.columns.indices.map { column in cut.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0 }
        var made = cut.map { line in
            line.enumerated().map { $0.offset == line.count - 1 ? $0.element : $0.element.padding(toLength: widths[$0.offset], withPad: " ", startingAt: 0) }.joined(separator: "  ")
        }
        if reply.hasMore { made.append("Only the first \(reply.rows.count) rows are shown.") }
        return (made + reply.notes).joined(separator: "\n")
    }

    static func text(_ value: JSONValue) -> String {
        switch value {
        case .null: "null"
        case .bool(let value): String(value)
        case .int(let value): String(value)
        case .double(let value): String(value)
        case .string(let value): value
        case .array, .object: (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// Text from a database can hold anything. Control characters would move a terminal's cursor.
    private static func short(_ text: String, _ limit: Int) -> String {
        let line = String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit + 1).map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }))
        return line.count > limit || text.unicodeScalars.count > limit + 1 ? String(line.prefix(limit - 1)) + "…" : line
    }
}
