import Foundation
import NoodleCore
import SQLite3
import Testing
@testable import NoodleData

/// A small shop in a real SQLite file, so these numbers are checked by hand and need no server.
@Suite struct DataDialectTests {
    private final class File {
        let url = FileManager.default.temporaryDirectory.appending(path: "noodle-\(UUID().uuidString).db")
        init(_ sql: String) throws {
            var database: OpaquePointer?
            defer { sqlite3_close_v2(database) }
            guard sqlite3_open(url.path(percentEncoded: false), &database) == SQLITE_OK, sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
                throw DataRefusal(database.map { String(cString: sqlite3_errmsg($0)) } ?? "no file")
            }
        }
        deinit { try? FileManager.default.removeItem(at: url) }
        func reader() throws -> any DataReader { try DataAddress(url.path(percentEncoded: false)).reader() }
    }

    /// Times as text, as seconds and as milliseconds. New York's clocks go back on 1 November 2026 at 06:00 UTC.
    private static let shop = """
        create table users (id integer primary key, email text, country text, is_staff boolean not null, created_at text not null);
        create table payments (id integer primary key, user_id integer not null references users, amount_cents integer not null, created_at integer not null);
        create table events (id integer primary key, user_id integer not null references users(id), name text not null, created_at integer not null);
        insert into users values (1, 'a@x.test', 'IN', 0, '2026-10-31 12:00:00'), (2, 'b@x.test', 'US', 0, '2026-11-01T04:30:00Z'), (3, 'c@x.test', 'US', 0, '2026-11-02 03:00:00'), (4, 'd@x.test', null, 1, '2026-11-03 09:00:00');
        insert into payments values (1, 1, 100, unixepoch('2026-11-01 12:00:00')), (2, 1, 301, unixepoch('2026-11-20 12:00:00')), (3, 2, 1000, unixepoch('2026-11-05 04:30:00')), (4, 3, 7, unixepoch('2026-10-01'));
        insert into events values (1, 1, 'open', unixepoch('2026-11-01 13:00:00') * 1000), (2, 1, 'open', unixepoch('2026-11-09 13:00:00') * 1000), (3, 3, 'open', unixepoch('2026-11-30 00:00:00') * 1000);
        """

    private func answers(_ json: String, zone: String = "UTC") async throws -> [[JSONValue]] {
        let file = try File(Self.shop), reader = try file.reader(), nobody = DataModel { _, _ in "" }
        let found = try await AskData(schema: reader.schema(), clock: DataClock(today: Shop.clock.today, zone: zone), model: nobody, reader: reader).run(Shop.plan(json)).rows
        await reader.close()
        withExtendedLifetime(file) {}
        return found
    }
    private func numbers(_ measure: String, _ more: String = "", zone: String = "UTC") async throws -> [[JSONValue]] {
        try await answers(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "# + measure + "}]" + more + "}", zone: zone)
    }

    @Test func commonCredentialValuesStayOutOfTheModelPrompt() async throws {
        let file = try File("""
            create table settings (id integer primary key, service_api_key text, appAccessKey text, product_private_key text, event_key text, plan_key text);
            with recursive sample(n) as (select 1 union all select n+1 from sample where n < 60)
            insert into settings select n, 'violet', 'turquoise', 'orange', 'checkout', 'monthly' from sample;
            """)
        defer { withExtendedLifetime(file) {} }
        let reader = try file.reader()
        let schema = try await reader.schema()
        await reader.close()
        let prompt = DataPrompt.system(schema, Shop.clock)
        for column in ["service_api_key", "appAccessKey", "product_private_key"] {
            let field = try #require(schema.column("settings." + column))
            #expect(field.values == nil)
        }
        for marker in ["violet", "turquoise", "orange"] { #expect(!prompt.contains(marker)) }
        #expect(schema.column("settings.event_key")?.values == ["checkout"])
        #expect(schema.column("settings.plan_key")?.values == ["monthly"])
    }

    @Test func repeatedIdsAndTwoLinksAreNoticed() async throws {
        let file = try File("""
            create table users (id integer primary key, created_at text);
            create table tenants_users (tenant_id integer not null, id integer not null, primary key (tenant_id, id));
            create table members (team_id integer not null, id integer not null unique, primary key (team_id, id));
            create table orders (id integer primary key, created_by integer references users, customer_id integer references users);
            """)
        let schema = try await file.reader().schema()
        #expect(schema.table("tenants_users")?.keyRepeats == true && schema.table("members")?.keyRepeats == false && schema.table("users")?.keyRepeats == false)
        let links = schema.table("orders")?.parents ?? []
        #expect(links.map(\.column) == ["customer_id"] && links.map(\.key) == ["id"] && links.first?.isOneOfSeveral == true, "\(links)")
    }

    /// SQLite lets a link point at an id that is not unique. Followed, one order of 100 would be 200.
    @Test func aDeclaredLinkToARepeatedIdIsNotFollowed() async throws {
        let file = try File("""
            create table orders (id integer primary key, user_id integer references users(id), amount integer);
            create table users (company_id integer not null, id integer not null, country text, primary key (company_id, id));
            insert into users values (1, 1, 'IN'), (2, 1, 'US'); insert into orders values (1, 1, 100);
            """)
        let schema = try await file.reader().schema()
        #expect(schema.table("users")?.keyRepeats == true && schema.table("orders")?.parents == [])
    }

    @Test func tablesOfAFileAreRead() async throws {
        let file = try File(Self.shop), schema = try await file.reader().schema()
        #expect(schema.engine == .sqlite && schema.people == "users" && schema.tables.map(\.name) == ["events", "payments", "users"])
        #expect(schema.column("users.created_at")?.clock == .text && schema.column("payments.created_at")?.clock == .seconds && schema.column("events.created_at")?.clock == .milliseconds)
        #expect(schema.column("users.is_staff")?.kind == .bool && schema.table("payments")?.parents == [.init(table: "users", column: "user_id", key: "id")])
        withExtendedLifetime(file) {}
    }

    @Test func daysAreThePersonsOwn() async throws {
        let daily = #", "per": "day", "period": {"from": "2026-10-31", "to": "2026-11-03"}"#
        #expect(try await numbers(#""source": "users", "count": "rows""#, daily) == [["2026-10-31", 1], ["2026-11-01", 1], ["2026-11-02", 1], ["2026-11-03", 1]].map { [.string($0[0] as? String ?? ""), .int(Int64($0[1] as? Int ?? 0))] })
        // 04:30 UTC is still half past midnight there; 03:00 a day later is 22:00 the evening before, after the clocks changed.
        #expect(try await numbers(#""source": "users", "count": "rows""#, daily, zone: "America/New_York") == [[.string("2026-10-31"), .int(1)], [.string("2026-11-01"), .int(2)], [.string("2026-11-03"), .int(1)]])
        #expect(try await numbers(#""source": "users", "count": "rows""#, #", "per": "week", "period": {"from": "2026-10-26", "to": "2026-11-08"}"#) == [[.string("2026-10-26"), .int(2)], [.string("2026-11-02"), .int(2)]])
    }

    @Test func middlesAndGapsAreExact() async throws {
        #expect(try await numbers(#""source": "payments", "count": "median", "field": "payments.amount_cents""#) == [[.double(2.005)]])
        // Four days and one, and a payment before signing up does not count. The clocks changed in between.
        let gap = #""source": "users", "count": "max", "days_from": "users.created_at", "days_to": {"first": {"source": "payments"}}"#
        #expect(abs((try await numbers(gap, zone: "America/New_York").first?.first?.double ?? 0) - 4) < 1e-6)
    }

    @Test func wordsForYesAndNoAreUnderstood() async throws {
        #expect(try await numbers(#""source": "users", "count": "rows", "where": [{"field": "users.is_staff", "op": "is", "values": ["true"]}]"#) == [[.int(1)]])
        #expect(try await numbers(#""source": "users", "count": "rows", "where": [{"field": "users.is_staff", "op": "is", "values": ["false"]}]"#) == [[.int(3)]])
    }

    @Test func timesExactlyOnAnEdgeCount() async throws {
        func signedUp(_ op: String) async throws -> [[JSONValue]] {
            try await numbers(##""source": "users", "count": "rows", "where": [{"field": "users.created_at", "op": "\##(op)", "values": ["2026-11-03 09:00"]}]"##)
        }
        #expect(try await signedUp("at_most") == [[.int(4)]])
        #expect(try await signedUp("more_than") == [[.int(0)]])
    }

    /// An app that changed how it writes a time, and one that took its log away when it quit.
    @Test func aColumnMayHoldTimesInSeveralWays() async throws {
        let file = try File("""
            pragma journal_mode = wal;
            create table visits (id integer primary key, created_at);
            insert into visits values (1, '2026-11-10 23:30:00'), (2, unixepoch('2026-11-10 12:00:00')), (3, unixepoch('2026-11-11 02:00:00') * 1000), (4, '2026-11-10');
            pragma wal_checkpoint(truncate);
            """)
        for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.url.path(percentEncoded: false) + end) }
        let reader = try file.reader(), schema = try await reader.schema(), nobody = DataModel { _, _ in "" }
        #expect(schema.column("visits.created_at")?.clock == .mixed)
        let plan = try Shop.plan(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "visits", "count": "rows"}], "per": "day"}"#)
        #expect(try await AskData(schema: schema, clock: DataClock(today: Shop.clock.today, zone: "America/New_York"), model: nobody, reader: reader).run(plan).rows == [[.string("2026-11-10"), .int(4)]])
        withExtendedLifetime(file) {}
    }

    @Test func longIdsKeepEveryDigit() throws {
        func asked(_ id: String) -> String {
            #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "users", "count": "rows", "where": [{"field": "users.id", "op": "is", "values": ["\#(id)"]}]}]}"#
        }
        for engine in DataEngine.allCases { #expect(try sql(engine, asked("1234567890123456789")).contains("in (1234567890123456789)")) }
        #expect(throws: DataRefusal("users.id is a number, not inf")) { try sql(.postgres, asked("inf")) }
    }

    @Test func aFileIsNeverChanged() async throws {
        let file = try File(Self.shop), before = try Data(contentsOf: file.url), reader = try file.reader()
        for sql in ["delete from users", "drop table events", "pragma user_version = 7", "vacuum", "attach '/tmp/noodle-never.db' as other"] { _ = try? await reader.rows(sql) }
        #expect(try await reader.rows("select count(*) from users") == [[.int(4)]])
        await reader.close()
        #expect(try Data(contentsOf: file.url) == before)
    }

    @Test func somethingElseIsNotADatabase() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "noodle-\(UUID().uuidString).txt")
        try Data(String(repeating: "This is a letter. ", count: 100).utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: DataRefusal("\(url.lastPathComponent) is not a SQLite database, or it is encrypted.")) { try await DataAddress(url.path(percentEncoded: false)).reader().schema() }
    }

    // MARK: How each one writes it

    private func sql(_ engine: DataEngine, _ json: String, zone: String = "UTC") throws -> String {
        var schema = Shop.schema
        schema.engine = engine
        return try DataQuery(Shop.plan(json), schema: schema, clock: DataClock(today: Shop.clock.today, zone: zone)).sql
    }

    @Test(arguments: [DataEngine.mysql, .sqlite, .clickhouse]) func wordsFromOutsideStayWords(_ engine: DataEngine) throws {
        let nasty = #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "users", "count": "rows", "where": [{"field": "users.email", "op": "is", "values": ["\\' or 1=1 -- "]}]}]}"#
        let made = try sql(engine, nasty)
        switch engine {
        case .mysql: #expect(made.contains("convert(0x5c27206f7220313d31202d2d20 using utf8mb4)") && !made.contains("1=1"))
        case .clickhouse: #expect(made.contains(#"'\\\' or 1=1 -- '"#))
        default: #expect(made.contains(#"'\'' or 1=1 -- '"#))
        }
        #expect(DataEngine.mysql.name("a`b") == "`a``b`" && DataEngine.clickhouse.name("a`\\b") == "`a\\`\\\\b`" && DataEngine.sqlite.name("a\"b") == "\"a\"\"b\"")
    }

    /// ClickHouse gives wrong numbers for a look-up per row, without saying so.
    @Test func clickHouseLooksThingsUpWithJoins() throws {
        let did = #"{"op": "did", "source": "payments", "where": [{"field": "payments.status", "op": "is", "values": ["succeeded"]}], "within_days": 7}"#
        for json in [#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "users", "count": "people", "where": [\#(did)]}]}"#,
                     #"{"kind": "retention", "title": "t", "start": {"source": "users"}, "back": {"source": "payments"}, "from_day": 7, "to_day": 13}"#] {
            let made = try sql(.clickhouse, json)
            #expect(made.contains(" left join (select ") && made.contains("groupArray(") && !made.contains("exists (") && !made.contains("(select count(*)"))
        }
    }

    @Test func aPeriodLetsTheDatabaseUseItsIndex() throws {
        let made = try sql(.mysql, #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "rows"}], "period": {"from": "2026-11-01", "to": "2026-11-30"}}"#, zone: "Asia/Kolkata")
        #expect(made.contains(".`created_at` >= '2026-10-31' and ") && made.contains(".`created_at` < '2026-12-02'") && made.contains("timestampadd(minute, 330, "))
    }

    @Test func zonesAreWrittenOut() {
        #expect(DataZone.minutes("UTC") { $0 } == "0" && DataZone.minutes("Asia/Kolkata") { $0 } == "330")
        let york = DataZone.minutes("America/New_York", since: Date(timeIntervalSince1970: 1_767_000_000), now: Date(timeIntervalSince1970: 1_797_000_000)) { "t >= '\($0)'" }
        #expect(york.contains("when t >= '2026-11-01 06:00:00' then -300 when t >= '2026-03-08 07:00:00' then -240"))
    }

    @Test func serverVersionsAreTold() {
        #expect(MySQLReader.isNewEnough("8.4.13", false) && MySQLReader.isNewEnough("9.1.0", false) && !MySQLReader.isNewEnough("5.7.44-log", false))
        #expect(MySQLReader.isNewEnough("5.5.5-10.11.6-MariaDB", true) && MySQLReader.isNewEnough("11.8.2-MariaDB", true) && !MySQLReader.isNewEnough("10.3.39-MariaDB", true))
        #expect(MySQLReader.isListing(" SHOW tables") && !MySQLReader.isListing("/* show */ set global x = 1") && !MySQLReader.isListing("shown"))
        #expect(MySQLReader.labels("enum('a','it''s')") == ["a", "it's"])
    }

    @Test func clickHouseTypesAreRead() {
        func column(_ type: String) -> DataSchema.Column { ClickHouseReader.column([.string("t"), .string("c"), .string(type), .string("")]) }
        #expect(column("LowCardinality(Nullable(String))").kind == .text && column("LowCardinality(Nullable(String))").nullable)
        #expect(column("DateTime64(3, 'UTC')").kind == .time && column("Date").kind == .day && column("Bool").kind == .bool && column("Array(String)").kind == .other)
        #expect(column(#"Enum8('new' = 1, 'it\'s' = 2)"#).values == ["new", "it's"])
    }
}
