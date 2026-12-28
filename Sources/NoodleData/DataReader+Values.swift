import Foundation
import NoodleCore

extension DataSchema {
    static let maxTables = 80
    /// Tables of tools, not of the app.
    static func isTool(_ table: String) -> Bool { table.range(of: "^(_prisma_migrations|schema_migrations|ar_internal_metadata|django_|knex_|flyway_|alembic_|pg_stat|sqlite_|_cf_|d1_|__|\\.inner)", options: .regularExpression) != nil }
}

extension DataReader {
    /// What every kind of database needs after its tables are listed: links, times, row counts and common values.
    func finish(_ tables: [DataSchema.Table], _ engine: DataEngine, leftOut: Int) async -> DataSchema {
        var made = tables
        DataSchema.addLinksByName(&made)
        if engine == .clickhouse { await findRepeats(&made) }
        DataSchema.dropLinksToRepeats(&made)
        let enough = ContinuousClock.now + .seconds(20)
        for i in made.indices {
            made[i].time = DataSchema.guessTime(made[i].columns)
            // Values only help Claude choose; a big database is not held up for them.
            if ContinuousClock.now < enough { await addCounts(&made[i], engine) }
        }
        made.sort { $0.name < $1.name }
        var schema = DataSchema(tables: made, people: DataSchema.guessPeople(made))
        (schema.leftOut, schema.engine) = (leftOut, engine)
        return schema
    }

    /// ClickHouse promises nothing about ids, so the tables that others are joined to, and the people, are counted.
    private func findRepeats(_ tables: inout [DataSchema.Table]) async {
        let asked = Set(tables.flatMap { $0.parents.map(\.table) } + [DataSchema.guessPeople(tables)].compactMap { $0 })
        for i in tables.indices where asked.contains(tables[i].name) && tables[i].column(tables[i].key) != nil {
            let key = DataEngine.clickhouse.name(tables[i].key)
            let found = try? await rows("select toInt64(count(\(key)) = uniqExact(\(key))) c0 from \(DataEngine.clickhouse.table(tables[i]))", limit: 1, seconds: 5)
            // Not known is not promised.
            tables[i].keyRepeats = found?.first?.first?.int != 1
        }
    }

    private func addCounts(_ table: inout DataSchema.Table, _ engine: DataEngine) async {
        let from = engine.table(table)
        // The server keeps an estimate; counting is only worth it for small tables.
        if table.rows < DataValues.mostRead, let count = try? await rows("select count(*) c0 from \(from)", seconds: 3).first?.first?.int { table.rows = Int(count) }
        guard table.rows >= DataValues.fewestRows else { return }
        let linked = Set(table.parents.map(\.column) + [table.key])
        for i in table.columns.indices where table.columns[i].kind == .text && table.columns[i].values == nil {
            let name = table.columns[i].name
            guard !linked.contains(name), !DataSchema.isPersonal(name, in: table.relation) else { continue }
            let quoted = engine.name(name)
            guard let found = try? await rows("""
                select x c0, n c1 from (select \(engine.top(16))x, count(*) n from (select \(engine.top(DataValues.mostRead))\(engine.label(engine.readable(quoted, table.columns[i]), .text)) x from \(from) where \(quoted) is not null\(engine.limit(DataValues.mostRead))) sampled
                group by x order by n desc, x\(engine.limit(16))) common order by 2 desc, 1
                """, seconds: 3), !found.isEmpty, found.count <= 15, found.allSatisfy({ $0.count == 2 }) else { continue }
            let common = found.filter { ($0[1].int ?? 0) >= DataValues.fewestEach }.compactMap(\.[0].string)
            guard !common.isEmpty, !DataSchema.lookPersonal(found.compactMap(\.[0].string), in: name) else { continue }
            table.columns[i].values = common
            table.columns[i].valuesAreComplete = common.count == found.count && table.rows <= DataValues.mostRead
        }
    }
}

/// A table of a few rows shows nobody's values, and a value only a few rows have is not shown either: it could be about one person.
enum DataValues {
    static let fewestRows = 50
    static let fewestEach = 5
    static let mostRead = 200_000
}
