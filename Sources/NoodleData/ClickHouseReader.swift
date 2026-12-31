import Foundation
import NoodleCore

/// ClickHouse over its HTTP interface. The server is told to refuse everything but reading.
public actor ClickHouseReader: DataReader {
    public nonisolated let address: DataAddress
    private let http: DataHTTP
    private let send: @Sendable (URLRequest) async throws -> (Int, Data)

    init(_ address: DataAddress, send: (@Sendable (URLRequest) async throws -> (Int, Data))? = nil) {
        self.address = address
        let http = DataHTTP(address)
        self.http = http
        self.send = send ?? { try await http.send($0) }
    }

    public func close() {}

    public func table(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable {
        // Each HTTP request is independent. A previous login or probe cannot vouch for this query.
        let settings = [
            "readonly": "1",
            "database": address.database, "default_format": "JSONCompact", "max_execution_time": "\(seconds)", "max_result_rows": "\(limit)", "result_overflow_mode": "break",
            "output_format_json_quote_64bit_integers": "0", "output_format_json_quote_denormals": "0", "cancel_http_readonly_queries_on_client_close": "1", "wait_end_of_query": "1",
            // The same meaning as in other databases: nothing found is empty and not zero, and a row replaced by a newer one is gone.
            "join_use_nulls": "1", "aggregate_functions_null_for_empty": "1", "final": "1", "prefer_column_name_to_alias": "1", "enable_extended_results_for_datetime_functions": "1",
            // Never part of an answer as if it were all of it.
            "timeout_overflow_mode": "throw", "read_overflow_mode": "throw", "group_by_overflow_mode": "throw",
        ]
        var request = try http.request("/", settings, seconds: seconds)
        request.httpMethod = "POST"
        request.httpBody = Data(sql.utf8)
        request.setValue(address.user, forHTTPHeaderField: "X-ClickHouse-User")
        if let password = address.password { request.setValue(password, forHTTPHeaderField: "X-ClickHouse-Key") }
        let (status, body) = try await send(request)
        guard status == 200 else {
            let said = String(decoding: body.prefix(2000), as: UTF8.self)
            throw refusal(said)
        }
        guard let found = try? JSONDecoder().decode(JSONValue.self, from: ExactNumber.quoted(body)),
              case .array(let columns)? = found["meta"], !columns.isEmpty,
              case .array(let rows)? = found["data"] else { throw refusal("") }
        let names = columns.compactMap { $0["name"]?.string }
        guard names.count == columns.count else { throw refusal("") }
        let values = try rows.prefix(limit).map { value in
            guard case .array(let row) = value, row.count == names.count else { throw refusal("") }
            return row
        }
        return DataTable(columns: names, rows: values)
    }

    private func refusal(_ said: String) -> DataRefusal {
        switch said.firstMatch(of: /Code: (\d+)/).flatMap({ Int($0.output.1) }) {
        case 516, 192, 193, 194: return DataRefusal(String(localized: "The database refused this user name or password."))
        case 81: return DataRefusal(String(localized: "There is no database named \(address.database) on \(address.host)."))
        case 159, 160: return DataRefusal(String(localized: "This took longer than 20 seconds, so it was stopped. A shorter period may help."))
        case 164 where said.contains("Cannot execute query in readonly mode"): return DataRefusal(String(localized: "Noodle only reads this database."))
        case 164: return DataRefusal(String(localized: "ClickHouse refused the settings Noodle needs to read safely. Use a login with SELECT rights that allows readonly = 1."))
        case 497: return DataRefusal(String(localized: "This login may not read that table: \(said)"))
        case .some: return DataRefusal(String(localized: "The database answered: \(said.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400).description)"))
        case nil: return DataRefusal(String(localized: "\(address.host) did not answer like ClickHouse. The port is that of its HTTP interface, usually 8123 or 8443."))
        }
    }

    // MARK: Tables

    public func canWrite() async throws -> Bool? {
        // Asked of the server's own list of rights. A login that may not see it is one with few rights.
        ((try? await rows("select count(*) from system.grants where (user_name = currentUser() or role_name in (select role_name from system.enabled_roles)) and access_type in ('ALL', 'INSERT', 'ALTER', 'ALTER TABLE', 'DROP', 'DROP TABLE', 'TRUNCATE')"))?.first?.first?.int ?? 0) > 0
    }

    public func schema() async throws -> DataSchema {
        let listed = try await rows("""
            select database c0, name c1, coalesce(total_rows, 0) c2 from system.tables where database = currentDatabase() and not is_temporary and engine not in ('Dictionary', 'Kafka', 'RabbitMQ', 'NATS', 'S3Queue', 'Null')
            order by 3 desc, 2
            """, limit: 2000)
        guard listed.allSatisfy({ $0.count == 3 }) else { throw refusal("") }
        let visible = listed.filter { !DataSchema.isTool($0[1].string ?? "") }
        guard !visible.isEmpty else {
            throw noTables(try await rows("select database c0 from system.tables where not is_temporary and lower(database) not in ('system', 'information_schema') group by database order by 1", limit: 200))
        }
        let fields = try await rows("select table c0, name c1, type c2, comment c3 from system.columns where database = currentDatabase() order by table, position", limit: 20_000)
        guard fields.allSatisfy({ $0.count == 4 }) else { throw refusal("") }
        let columns = Dictionary(grouping: fields) { $0[0].string ?? "" }
        let made = visible.prefix(DataSchema.maxTables).map { row in
            DataSchema.Table(schema: row[0].string ?? "", relation: row[1].string ?? "", columns: (columns[row[1].string ?? ""] ?? []).map(Self.column), rows: Int(row[2].int ?? 0), alone: true)
        }
        return await finish(made, .clickhouse, leftOut: visible.count - made.count)
    }

    static func column(_ row: [JSONValue]) -> DataSchema.Column {
        var type = row[2].string ?? "", nullable = false
        for wrapper in ["LowCardinality(", "Nullable("] where type.hasPrefix(wrapper) {
            if wrapper == "Nullable(" { nullable = true }
            type = String(type.dropFirst(wrapper.count).dropLast())
        }
        let kind: DataSchema.Column.Kind = switch type {
        case "Bool": .bool
        case "Date", "Date32": .day
        case "String": .text
        case _ where type.hasPrefix("DateTime"): .time
        case _ where type.hasPrefix("Enum") || type.hasPrefix("FixedString"): .text
        case _ where type.hasPrefix("Int") || type.hasPrefix("UInt") || type.hasPrefix("Float") || type.hasPrefix("Decimal"): .number
        default: .other
        }
        var column = DataSchema.Column(name: row[1].string ?? "", type: kind == .time ? "time" : kind == .text ? "text" : type.lowercased(), kind: kind)
        column.nullable = nullable
        column.note = row[3].string.flatMap { $0.isEmpty ? nil : $0 }
        if type.hasPrefix("Enum") { column.values = type.matches(of: #/'((?:[^'\\]|\\.)*)' = /#).map { String($0.output.1).replacing(#/\\(.)/#) { $0.output.1 } } }
        return column
    }
}
