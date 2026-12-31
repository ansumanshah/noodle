import Foundation
import NoodleCore
import NoodleData

/// The demo page: a made-up habit app. Nothing is connected and nothing is asked.
@MainActor enum DataDemo {
    static let clock: DataClock = { (try? DataDay("2026-12-20")).map { DataClock(today: $0, zone: "UTC") } ?? .now() }()

    static let schema: DataSchema = {
        func column(_ name: String, _ type: String, _ kind: DataSchema.Column.Kind, _ values: [String]? = nil) -> DataSchema.Column {
            var column = DataSchema.Column(name: name, type: type, kind: kind)
            column.values = values
            return column
        }
        var users = DataSchema.Table(schema: "public", relation: "users", columns: [
            column("id", "integer", .number), column("country", "text", .text, ["IN", "US", "GB", "DE"]), column("platform", "text", .text, ["ios", "android", "web"]),
            column("is_staff", "boolean", .bool), column("created_at", "time", .time)], rows: 6000)
        users.time = "created_at"
        var payments = DataSchema.Table(schema: "public", relation: "payments", columns: [
            column("id", "integer", .number), column("user_id", "integer", .number), column("amount_cents", "integer", .number),
            column("status", "text", .text, ["succeeded", "failed", "refunded"]), column("created_at", "time", .time)], rows: 1098)
        payments.time = "created_at"
        payments.parents = [.init(table: "users", column: "user_id", key: "id")]
        return DataSchema(tables: [payments, users], people: "users")
    }()

    static func answer(_ json: String, _ rows: [[JSONValue]]) -> DataAnswer? {
        guard case .plan(let plan) = try? DataReply(text: json), let query = try? DataQuery(plan, schema: schema, clock: clock) else { return nil }
        return DataAnswer(plan: plan, query: query, rows: rows, notes: plan.warnings(clock))
    }

    static let weekly = answer("""
        {"kind": "numbers", "title": "New users by week and platform", "per": "week", "by": ["users.platform"], "period": {"from": "2026-10-26", "to": "2026-12-19"},
         "measures": [{"name": "New users", "source": "users", "count": "rows", "where": [{"field": "users.is_staff", "op": "is", "values": [false]}]}]}
        """, ["2026-10-26", "2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23", "2026-11-30", "2026-12-07", "2026-12-14"].enumerated().flatMap { i, week in
            [("android", [88, 91, 97, 94, 99, 86, 101, 84]), ("ios", [131, 128, 140, 137, 139, 119, 142, 121]), ("web", [38, 41, 36, 40, 43, 36, 40, 39])]
                .map { [.string(week), .string($0.0), .int($0.1[i])] }
        })

    static let store: DataStore = {
        if DemoFlags.has("--demo-data=query") { return workspace(.query) }
        return arrange(.row, in: make(weekly, asked: "new users by week on each platform"))
    }()
    /// The real one, and the copy on this Mac.
    static let connections = DataConnections(demo: [store, arrange(.row, in: make(nil, at: "postgres://reader@localhost/plume_dev"))])

    /// The three charts a person meets first.
    static let overview: [DataAnswer] = {
        let plans = schema.starters(clock)
        guard plans.count == 3 else { return [] }
        let weeks = [168, 181, 204, 197, 226, 219, 243, 258, 251, 272, 266, 283, 244], days = (0..<30).map { 34 + $0 / 2 + [0, 3, 5, 4, 2, -6, -9][$0 % 7] }
        @MainActor func over(_ plan: DataPlan, _ values: [Int], _ step: Int) -> DataAnswer? {
            guard let query = try? DataQuery(plan, schema: schema, clock: clock), let from = plan.period.flatMap({ try? DataDay($0.from) }) else { return nil }
            return DataAnswer(plan: plan, query: query, rows: values.enumerated().map { [.string(from.adding($0 * step).text), .int(Int64($1))] }, notes: plan.warnings(clock))
        }
        let countries = (try? DataQuery(plans[2], schema: schema, clock: clock)).map { DataAnswer(plan: plans[2], query: $0, rows: [[.string("IN"), .int(2190)], [.string("US"), .int(1764)], [.string("GB"), .int(1105)], [.string("DE"), .int(941)]], notes: []) }
        return [over(plans[0], weeks, 7), over(plans[1], days, 1), countries].compactMap(\.self)
    }()

    static func make(_ answer: DataAnswer?, asked: String? = nil, trend: DataSeries? = nil, chosen: DataPlan? = nil, at text: String = "postgres://reader@db.example.com/plume") -> DataStore {
        let store = DataStore(id: UUID(), secrets: .memory(), clock: { clock }, demo: true)
        if let address = try? DataAddress(text) {
            store.fill(address: address, schema: schema, answer: answer, asked: asked, overview: overview, trend: trend, chosen: chosen, rows: { _, _ in throw DataRefusal(String(localized: "The demo has no database.")) })
        }
        return store
    }

    // MARK: Rows

    static let payments: [[JSONValue]] = (0..<60).map { i in
        let status = i % 9 == 2 ? "failed" : i % 14 == 5 ? "refunded" : "succeeded", minutes = 17 * 60 + 42 - i * 37 % 900
        return [.int(Int64(1098 - i)), .int(Int64([4127, 2210, 5031, 388, 1764, 5902, 2977][i % 7])), .int([999, 9900, 999, 499, 9900, 999, 1999][i % 7]), .string(status),
                .string(String(format: "2026-12-%02d %02d:%02d:09", 19 - i / 6, minutes / 60, minutes % 60))]
    }

    static let users: [[JSONValue]] = (0..<60).map { i in
        let countries = ["IN", "US", "IN", "GB", "DE", "US"], platforms = ["ios", "android", "web"]
        let day = 19 - i / 9, hour = 21 - (i % 9) * 2, minute = (i * 13) % 60
        let time = String(format: "2026-12-%02d %02d:%02d:41", day, hour, minute)
        return [.int(Int64(6000 - i)), .string(countries[i % 6]), .string(platforms[i % 3]), .bool(i % 23 == 7), .string(time)]
    }
    /// The demo looks through these; it does not filter or sort them.
    static let rows: AskData.Rows = { sql, _ in
        let isUsers = sql.contains("\"users\" a")
        if sql.hasPrefix("select count(*)") { return [[.int(isUsers ? 6000 : 3)]] }
        guard isUsers else { return await payments }
        let everyone = await users
        return sql.contains(" limit 1 ") ? [everyone[6]] : everyone
    }

    enum Scene { case row, chat, query }
    /// The same workspace a person has, filled with the made-up app.
    static func workspace(_ scene: Scene) -> DataStore { arrange(scene, in: make(nil)) }

    private static func arrange(_ scene: Scene, in store: DataStore) -> DataStore {
        let workspace = store.workspace
        workspace.use(schema, clock: { clock }, model: nil, rows: rows)
        func browser(_ browse: DataBrowse, _ rows: [[JSONValue]], _ total: Int, selected: Int? = nil) -> DataBrowser {
            let made = DataBrowser()
            var links = selected.map { DataLink.around(rows[$0], in: schema.table(browse.table) ?? schema.tables[0], schema) } ?? []
            for i in links.indices { links[i].row = [.int(4127), .string("IN"), .string("ios"), .bool(false), .string("2026-10-02 09:14:00")] }
            made.fill(schema, browse, rows: rows, total: total, selected: selected, links: links)
            return made
        }
        let failed = payments.filter { $0[3] == .string("failed") }
        workspace.add(.table(browser(DataBrowse(table: "users"), users, 6000)))
        workspace.add(.table(scene == .row ? browser(DataBrowse(table: "payments"), payments, 1098, selected: 3)
                : browser(DataBrowse(table: "payments", conditions: [.field("payments.status", .is, [.text("failed")])]), failed, failed.count)))
        let table = workspace.currentID
        let sql = """
        select u.country, count(*) as payments, sum(p.amount_cents) / 100.0 as revenue
        from payments p
        join users u on u.id = p.user_id
        where p.status = 'succeeded' -- refunds left out
        group by u.country
        order by revenue desc
        """
        workspace.add(.query(DataConsole(text: sql, number: 1, output: .init(columns: ["country", "payments", "revenue"], rows: [
            [.string("US"), .int(301), .double(9120.99)],
            [.string("IN"), .int(352), .double(6214.48)],
            [.string("GB"), .int(171), .double(4402.29)],
            [.string("DE"), .int(140), .double(3518.6)],
        ], seconds: 0.012))))
        if scene != .query { workspace.currentID = table }
        workspace.side = scene == .row ? .row : scene == .chat ? .chat : nil
        if scene == .chat { store.chat.fill([.init(question: "How many people sign up each week?", answer: overview.first, steps: [
            .init(phase: .planning, elapsed: .milliseconds(1400)), .init(phase: .reading, elapsed: .milliseconds(83)),
        ])]) }
        return store
    }
}
