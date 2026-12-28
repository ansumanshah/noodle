import Foundation
import NoodleCore

extension PostgresReader {
    /// Whether this login could change data if something else used it.
    public func canWrite() async throws -> Bool? {
        try await rows("""
            select (select rolsuper from pg_roles where rolname = current_user) or exists (
              select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where c.relkind in ('r', 'p') and n.nspname not in ('pg_catalog', 'information_schema') and n.nspname !~ '^pg_'
                and has_table_privilege(c.oid, 'INSERT, UPDATE, DELETE, TRUNCATE')) as c0
            """).first?.first == .bool(true)
    }

    private static let maxTables = DataSchema.maxTables
    /// Tables of tools and hosting services, not of the app.
    private static let ignored = """
        n.nspname not in ('pg_catalog', 'information_schema', 'auth', 'storage', 'realtime', 'vault', 'extensions', 'graphql', 'graphql_public', 'cron', 'net',
          'pgbouncer', 'pgsodium', 'supabase_functions', 'supabase_migrations', 'drizzle', 'hdb_catalog', '_timescaledb_catalog', '_timescaledb_internal')
        and n.nspname !~ '^pg_' and c.relname !~ '^(_prisma_migrations|schema_migrations|ar_internal_metadata|django_|knex_|flyway_|alembic_|pg_stat|__)'
        """

    /// Tables, columns, links and the few values each short column holds.
    public func schema() async throws -> DataSchema {
        let tables = try await rows("""
            select n.nspname c0, c.relname c1, greatest(c.reltuples, 0)::bigint c2 from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where c.relkind in ('r', 'p', 'v', 'm') and not c.relispartition and \(Self.ignored) and has_schema_privilege(n.oid, 'USAGE') and has_table_privilege(c.oid, 'SELECT')
            order by c.reltuples desc, 1, 2
            """, limit: 2000)
        guard !tables.isEmpty else {
            throw noTables(try await rows("select datname c0 from pg_database where datallowconn and not datistemplate and datname <> current_database() and has_database_privilege(oid, 'CONNECT') order by 1", limit: 200))
        }
        let kept = tables.prefix(Self.maxTables)
        let columns = try await rows("""
            select n.nspname c0, c.relname c1, a.attname c2, format_type(a.atttypid, null) c3, t.typcategory::text c4, not a.attnotnull c5, col_description(c.oid, a.attnum) c6,
              (select json_agg(e.enumlabel order by e.enumsortorder) from pg_enum e where e.enumtypid = a.atttypid) c7
            from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace join pg_type t on t.oid = a.atttypid
            where a.attnum > 0 and not a.attisdropped and c.relkind in ('r', 'p', 'v', 'm') and \(Self.ignored) and has_column_privilege(c.oid, a.attnum, 'SELECT')
            order by 1, 2, a.attnum
            """, limit: 20_000)
        let byTable = Dictionary(grouping: columns) { [$0[0], $0[1]] }
        var made = kept.map { row in
            DataSchema.Table(schema: row[0].string ?? "", relation: row[1].string ?? "", columns: (byTable[[row[0], row[1]]] ?? []).map(Self.column), rows: Int(row[2].int ?? 0))
        }
        try await addKeys(&made)
        return await finish(made, .postgres, leftOut: tables.count - kept.count)
    }

    private static func column(_ row: [JSONValue]) -> DataSchema.Column {
        let type = row[3].string ?? ""
        let labels: [String]? = if case .array(let list) = row[7] { list.compactMap(\.string) } else { nil }
        let kind: DataSchema.Column.Kind = switch row[4].string {
        case _ where labels != nil: .text
        case "S": .text
        case "N": type == "money" ? .other : .number
        case "B": .bool
        case "D": type == "date" ? .day : type.hasPrefix("timestamp") ? .time : .other
        default: type == "citext" ? .text : .other
        }
        var column = DataSchema.Column(name: row[2].string ?? "", type: kind == .time ? "time" : kind == .text ? "text" : type, kind: kind)
        column.isZoneless = type == "timestamp without time zone"
        column.nullable = row[5] == .bool(true)
        column.note = row[6].string
        column.values = labels
        return column
    }

    private func addKeys(_ tables: inout [DataSchema.Table]) async throws {
        let keys = try await rows("""
            select n.nspname c0, c.relname c1, k.contype::text c2, a.attname c3, pn.nspname c4, p.relname c5, pa.attname c6
            from pg_constraint k join pg_class c on c.oid = k.conrelid join pg_namespace n on n.oid = c.relnamespace
            join pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
            left join pg_class p on p.oid = k.confrelid left join pg_namespace pn on pn.oid = p.relnamespace
            left join pg_attribute pa on pa.attrelid = k.confrelid and pa.attnum = k.confkey[1]
            where k.contype in ('p', 'f') and cardinality(k.conkey) = 1 order by k.conrelid, k.conkey[1]
            """, limit: 20_000)
        // Tables told apart by several columns, whose `id` alone is not promised to be unique.
        let shared = try await rows("""
            select n.nspname c0, c.relname c1 from pg_constraint k join pg_class c on c.oid = k.conrelid join pg_namespace n on n.oid = c.relnamespace
            where k.contype = 'p' and cardinality(k.conkey) > 1 and not exists (select 1 from pg_index u join pg_attribute a on a.attrelid = u.indrelid and a.attnum = u.indkey[0]
              where u.indrelid = k.conrelid and u.indisunique and u.indisvalid and u.indnatts = 1 and u.indpred is null and a.attname = 'id')
            """, limit: 20_000)
        for i in tables.indices {
            // A uuid is made to be unique anywhere.
            tables[i].keyRepeats = tables[i].column("id")?.type != "uuid" && shared.contains { $0[0].string == tables[i].schema && $0[1].string == tables[i].relation }
            for row in keys where row[0].string == tables[i].schema && row[1].string == tables[i].relation {
                guard let column = row[3].string else { continue }
                if row[2].string == "p" { tables[i].key = column; continue }
                guard let parent = tables.first(where: { $0.schema == row[4].string && $0.relation == row[5].string }), let key = row[6].string else { continue }
                tables[i].link(.init(table: parent.name, column: column, key: key))
            }
        }
    }
}
