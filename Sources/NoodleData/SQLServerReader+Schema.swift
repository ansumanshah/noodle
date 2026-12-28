import Foundation
import NoodleCore

extension SQLServerReader {
    public func canWrite() async throws -> Bool? {
        let found = try await rows("""
            select max(has_perms_by_name(quotename(db_name()), 'DATABASE', p.name)) c0,
              max(case when exists (select 1 from sys.objects o where o.is_ms_shipped = 0 and o.type in ('U', 'V', 'P')
                and (p.name <> 'EXECUTE' or o.type = 'P') and (p.name = 'EXECUTE' or o.type <> 'P')
                and has_perms_by_name(quotename(schema_name(o.schema_id)) + '.' + quotename(o.name), 'OBJECT', p.name) = 1) then 1 else 0 end) c1
            from (values ('INSERT'), ('UPDATE'), ('DELETE'), ('ALTER'), ('EXECUTE')) p(name)
            """, limit: 1)
        guard let row = found.first, row.count == 2 else { return nil }
        return row[0].int == 1 || row[1].int == 1 ? true : row[0].int == nil ? nil : false
    }

    public func schema() async throws -> DataSchema {
        // Without a name in the address this is the login's first database, often the server's own.
        if address.database.isEmpty, case let others = try await databases(), !others.isEmpty { throw noTables(others) }
        let listed = try await rows("""
            select schema_name(o.schema_id) c0, o.name c1, coalesce((select sum(p.rows) from sys.partitions p where p.object_id = o.object_id and p.index_id in (0, 1)), 0) c2, o.object_id c3
            from sys.objects o where o.type in ('U', 'V') and o.is_ms_shipped = 0
              and has_perms_by_name(quotename(schema_name(o.schema_id)) + '.' + quotename(o.name), 'OBJECT', 'SELECT') = 1 order by 3 desc, 1, 2
            """, limit: 2000).filter { !DataSchema.isTool($0[1].string ?? "") }
        guard !listed.isEmpty else { throw noTables(try await databases()) }
        let columns = Dictionary(grouping: try await rows("""
            select c.object_id c0, c.name c1, case when c.system_type_id <> 240 then type_name(c.system_type_id) when t.name in ('hierarchyid', 'geography', 'geometry') then t.name else 'custom' end c2,
              cast(c.is_nullable as int) c3, cast(e.value as nvarchar(4000)) c4
            from sys.columns c join sys.objects o on o.object_id = c.object_id join sys.types t on t.user_type_id = c.user_type_id
            left join sys.extended_properties e on e.class = 1 and e.major_id = c.object_id and e.minor_id = c.column_id and e.name = 'MS_Description'
            where o.type in ('U', 'V') and o.is_ms_shipped = 0 order by c.object_id, c.column_id
            """, limit: 50_000)) { $0[0].int ?? 0 }
        var made: [DataSchema.Table] = [], places: [Int64: Int] = [:]
        for row in listed.prefix(DataSchema.maxTables) {
            let id = row[3].int ?? 0, schema = row[0].string ?? ""
            places[id] = made.count
            made.append(.init(schema: schema, relation: row[1].string ?? "", columns: (columns[id] ?? []).map(Self.column), rows: Int(row[2].int ?? 0), alone: schema == "dbo"))
        }
        try await addKeys(&made, places)
        return await finish(made, .sqlserver, leftOut: listed.count - made.count)
    }

    private func databases() async throws -> [[JSONValue]] {
        try await rows("""
            select name c0 from sys.databases where state = 0 and has_dbaccess(name) = 1
              and name not in ('master', 'tempdb', 'model', 'msdb', 'rdsadmin', 'SSISDB', 'distribution') order by 1
            """, limit: 200)
    }

    private func addKeys(_ made: inout [DataSchema.Table], _ places: [Int64: Int]) async throws {
        // Every column of a primary key, and whether the table has an `id` that is unique by itself.
        let keys = try await rows("""
            select i.object_id c0, col_name(k.object_id, k.column_id) c1, count(*) over (partition by i.object_id) c2,
              case when exists (select 1 from sys.indexes u join sys.index_columns c on c.object_id = u.object_id and c.index_id = u.index_id
                where u.object_id = i.object_id and u.is_unique = 1 and u.has_filter = 0 and c.key_ordinal > 0 group by u.index_id
                having count(*) = 1 and max(lower(col_name(c.object_id, c.column_id))) = 'id') then 1 else 0 end c3
            from sys.indexes i join sys.index_columns k on k.object_id = i.object_id and k.index_id = i.index_id
            where i.is_primary_key = 1 and k.key_ordinal > 0 order by i.object_id, k.key_ordinal
            """, limit: 20_000)
        for key in keys {
            guard let i = places[key[0].int ?? 0], let column = key[1].string else { continue }
            // Tables told apart by several columns, whose `id` alone is not promised to be unique.
            if key[2].int == 1 { made[i].key = column } else { made[i].keyRepeats = key[3].int != 1 }
        }
        let links = try await rows("""
            select f.parent_object_id c0, col_name(f.parent_object_id, f.parent_column_id) c1, f.referenced_object_id c2, col_name(f.referenced_object_id, f.referenced_column_id) c3
            from sys.foreign_key_columns f where not exists (select 1 from sys.foreign_key_columns o where o.constraint_object_id = f.constraint_object_id and o.constraint_column_id > 1)
            order by 1, f.parent_column_id, 3
            """, limit: 20_000)
        for link in links {
            guard let i = places[link[0].int ?? 0], let parent = places[link[2].int ?? 0], let column = link[1].string, let target = link[3].string else { continue }
            made[i].link(.init(table: made[parent].name, column: column, key: target))
        }
    }

    static func column(_ row: [JSONValue]) -> DataSchema.Column {
        let type = row[2].string ?? ""
        let (shown, kind): (String, DataSchema.Column.Kind) = switch type {
        case "tinyint", "smallint", "int", "bigint", "decimal", "numeric", "money", "smallmoney", "float", "real": (type, .number)
        case "bit": ("boolean", .bool)
        case "date": ("date", .day)
        case "datetime", "smalldatetime", "datetime2", "datetimeoffset": ("time", .time)
        case "char", "varchar", "nchar", "nvarchar": ("text", .text)
        // The old long types, which cannot be compared as they are.
        case "text", "ntext": ("long text", .text)
        case "uniqueidentifier": ("uuid", .other)
        case "time": ("time of day", .other)
        default: (type, .other)
        }
        var column = DataSchema.Column(name: row[1].string ?? "", type: shown, kind: kind)
        column.isZoneless = kind == .time && type != "datetimeoffset"
        column.nullable = row[3].int == 1
        column.note = row[4].string.flatMap { $0.isEmpty ? nil : $0 }
        return column
    }
}
