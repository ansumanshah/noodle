import Foundation
import NoodleCore
import Testing
@testable import NoodleData

/// What Noodle lets through to SQL Server, and how it writes its own questions. No server is needed.
@Suite struct SQLServerTests {
    // MARK: One question and nothing else

    @Test(arguments: [
        "select 1", " \n(select 1)", "SELECT id FROM users ORDER BY id OFFSET 0 ROWS FETCH NEXT 5 ROWS ONLY", "select 1 union all select 2 except select 3", "select 1;", "select 1 ; -- by hand\n;",
        "with a as (select 1 x), b (y) as (select 2) select * from a, b", "with a as (select 1 x) (select x from a)", "select [into], \"drop\", 'delete; exec' from [update]", "select 'it''s', N'a]b', [a]]; drop]",
        "select 1.5e-3, .5, 0xFF, $5, 1. from t with (nolock)", "select (select max(id) from users) m, case when 1 = 1 then 2 end", "select naïve, 名前, updated_at, created, settings, intono from t",
        "select row_number() over (order by id) from t where exists (select 1) and id in (select 2)", "select /* a /* nested */ comment */ 1", "select @@version", "select 1 -- insert into\n + 2",
    ]) func questionsGoThrough(_ sql: String) throws { #expect(try !SQLServerGuard.checked(sql).isEmpty) }

    @Test(arguments: [
        "", " -- nothing", "delete from users", "select * into copy from users", "select 1; delete from users", "select 1 delete from users", "select 1 select 2", "with a as (select 1 x) select * from a select 2",
        "(select 1) select 2", "with a as (select 1 x) (select x from a) select 2", "with a as (select 1 x) delete from a", "with a as (select 1 x) insert users select x from a",
        "exec sp_who", "sp_who", "select 1 exec sp_who", "select 1 EXECUTE('drop table users')", "select 1 commit", "commit select 1", "select 1 rollback transaction", "select 1 begin tran", "select 1 save tran a",
        "select 1 set implicit_transactions on", "select 1 declare @a int", "select 1 use master", "select 1 waitfor delay '1:00'", "select 1 if 1 = 1 select 2", "select 1 while 1 = 1 select 2", "select 1 print 'x'",
        "select * from openrowset('a', 'b', 'c')", "select * from OpenQuery(other, 'delete from t')", "select * from opendatasource('a', 'b').c.d.e", "select next value for numbers", "select 1 dbcc freeproccache", "select 1 kill 52",
        "select 1 merge users using a on 1 = 1", "select 1 truncate table users", "select 1 grant select to public", "select 1 reconfigure", "select 1 shutdown", "select 1 bulk insert a from 'b'", "select * from users with (updlock)",
        // Joined to a number, inside something unfinished, or after a mark that only looks harmless.
        "select 1into copy from users", "select 1.into copy from users", "select 1e5into copy from users", "select 0x1Finto copy from users", "select $5into copy from users", "select 1exec sp_who", "select 'a'into copy from users",
        "select 'a", "select [a", "select \"a", "select 1 /* a /* b */ delete from users", "select 1 /* */ delete from users", "select 1 --\rdelete from users", "select 1 --\n;delete from users", "select 'a''' delete from users",
        "select [a]]] delete from users", "select {fn now()}", "select 1; /* */ ; delete from users", "select 1)", "select (select 1 delete from users)",
        // Letters some servers take for others.
        "select * ｉｎｔｏ copy from users", "select * ınto copy from users", "select * İNTO copy from users", "select * íntō copy from users", "select 1 ； delete from users", "select 1\u{0000}delete from users", "select 1\u{00A0}delete from users", "select 1\u{200B} from users", "select 'a\u{0000}'",
    ]) func anythingElseIsRefused(_ sql: String) { #expect(throws: DataRefusal.self, "\(sql)") { try SQLServerGuard.checked(sql) } }

    @Test func commentsNeverReachTheServerAndNamesStay() throws {
        #expect(try SQLServerGuard.checked("select 'a -- b', [/* c */] /* d */ from t -- e\n;") == "select 'a -- b', [/* c */]   from t")
        #expect(throws: DataRefusal("Noodle only reads, so Open cannot be used here. If it is a name, write [Open].")) { try SQLServerGuard.checked("select Open from days") }
    }

    /// Text is data, whatever is in it.
    @Test func wordsFromOutsideStayWords() throws {
        for word in ["'; delete from users --", "\\'", "a]b", "/*", "'';exec('x')", "’; drop table users"] {
            let made = "select 1 where a = \(DataEngine.sqlserver.text(word))"
            #expect(try SQLServerGuard.checked(made) == made)
        }
        #expect(DataEngine.sqlserver.text("it's") == "N'it''s'" && DataEngine.sqlserver.name("a]b") == "[a]]b]")
        #expect(try SQLServerGuard.checked("select 1 from \(DataEngine.sqlserver.name("a] delete from b"))").hasSuffix("[a]] delete from b]"))
    }

    // MARK: Its own questions

    private var schema: DataSchema { var made = Shop.schema; made.engine = .sqlserver; return made }
    private func sql(_ json: String, _ zone: String = "UTC") throws -> String { try DataQuery(Shop.plan(json), schema: schema, clock: DataClock(today: Shop.clock.today, zone: zone)).sql }

    private static let more = [
        #"{"kind": "retention", "title": "t", "start": {"source": "users"}, "back": {"source": "payments"}, "from_day": 7, "to_day": 13, "by": ["users.country"]}"#,
        #"{"kind": "retention", "title": "t", "start": {"source": "users"}, "back": {"source": "payments"}, "from_day": 0, "to_day": 6}"#,
        #"{"kind": "funnel", "title": "t", "steps": [{"name": "a", "source": "users"}, {"name": "b", "source": "payments"}], "within_days": 30, "by": ["users.country"]}"#,
        #"{"kind": "funnel", "title": "t", "steps": [{"name": "a", "source": "users"}, {"name": "b", "source": "payments"}, {"name": "c", "source": "payments"}], "within_days": 30}"#,
        #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "sum", "field": "payments.amount_cents"}], "by": ["users.country"], "order": "lowest", "limit": 5}"#,
        #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "rows"}], "by": ["users.country"], "limit": 5}"#,
    ]

    @Test func everyQuestionPassesItsOwnCheckInItsOwnWords() throws {
        var (made, left) = (0, Set<String>())
        for json in Self.more + DataEnginesTests.more {
            guard let plan = try? Shop.plan(json) else { Issue.record("\(json)"); continue }
            for zone in ["UTC", "Asia/Kolkata"] {
                guard let written = try? DataQuery(plan, schema: schema, clock: DataClock(today: Shop.clock.today, zone: zone)) else { left.insert(plan.title); continue }
                made += 1
                if ProcessInfo.processInfo.environment["NOODLE_DATA_PRINT"] != nil { print("-- \(json)\n\(written.sql)\n") }
                #expect(throws: Never.self, "\(written.sql)") { try SQLServerGuard.checked(written.sql) }
                for other in [" limit ", " true", " using (", "nulls last", "::", "`", "group by 1", " on true", "false "] { #expect(!written.sql.contains(other), "\(other) in \(written.sql)") }
            }
        }
        // Those are about tables this small shop does not have.
        #expect(made >= 14, "\(made) made, without \(left)")
        for zone in TimeZone.knownTimeZoneIdentifiers + ["Asia/Kolkata", "Asia/Kathmandu", "America/New_York"] where zone != "Antarctica/Troll" { #expect(DataZone.windows(zone) != nil, "\(zone)") }
        for browse in [DataBrowse(table: "payments"), DataBrowse(table: "users", order: .init(column: "country", ascending: true))] {
            let written = try browse.sql(schema, Shop.clock, offset: 200)
            #expect(written.hasSuffix(" offset 200 rows fetch next 200 rows only"))
            #expect(throws: Never.self) { try SQLServerGuard.checked(written) }
        }
        #expect(try SQLServerGuard.checked("select 1") == "select 1" && SQLServerReader.settings(limit: 5, seconds: 20).hasSuffix("begin transaction"))
    }

    @Test func aMedianIsFoundBesideTheRows() throws {
        let made = try sql(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "median", "field": "payments.amount_cents"}], "by": ["users.country"]}"#)
        #expect(made.contains("percentile_cont(0.5) within group (order by x) over (partition by d0)") && made.contains("max(middle) v"))
    }

    @Test func daysAreThePersonsOwnAndWeeksStartOnMonday() throws {
        let made = try sql(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "rows"}], "per": "week", "period": {"from": "2026-11-02", "to": "2026-11-29"}}"#, "Asia/Kolkata")
        #expect(made.contains("at time zone N'India Standard Time'") && made.contains("datediff(day, cast('0001-01-01' as datetime2), ") && !made.contains("datepart"))
        #expect(DataZone.windows("America/New_York") == "Eastern Standard Time" && DataZone.windows("Europe/Kyiv") == "FLE Standard Time" && DataZone.windows("UTC") == "UTC" && DataZone.windows("Mars/Base") == nil)
        #expect(throws: DataRefusal.self) { try sql(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "rows"}]}"#, "Mars/Base") }
    }

    // MARK: Addresses and types

    @Test func addressesAreReadAndOtherLoginsRefused() throws {
        for scheme in ["sqlserver", "mssql"] {
            let address = try DataAddress("\(scheme)://sa:p%40ss@db.example.test/shop")
            #expect(address.kind == .sqlserver && address.port == 1433 && address.password == "p@ss" && address.database == "shop" && address.encryption == .verified && address.reader() is SQLServerReader)
        }
        let here = try DataAddress("sqlserver://sa:x@127.0.0.1:1500")
        #expect(here.encryption == .off && here.port == 1500 && here.database.isEmpty && here.description == "SQL Server on 127.0.0.1")
        #expect(try here.choosing("my shop").database == "my shop")
        for other in ["sqlserver://CORP%5Cann:x@host/shop", "sqlserver://ann:x@host/shop?authentication=ActiveDirectoryPassword", "sqlserver://ann:x@host/shop?Trusted_Connection=yes", "sqlserver://ann:x@host/shop?integratedSecurity=true"] {
            #expect(throws: DataRefusal("Noodle signs in to SQL Server with a SQL login, a name and a password. Windows and Microsoft Entra logins do not work yet."), "\(other)") { try DataAddress(other) }
        }
        #expect(throws: DataRefusal.self) { try DataAddress("sqlserver://ann:x@host/shop?sslmode=disable") }
    }

    @Test func aContainerSaysHowToSignIn() throws {
        #expect(DataNearby.ports[1433] == .sqlserver)
        for name in ["MSSQL_SA_PASSWORD", "SA_PASSWORD"] {
            let found = try DataAddress(#require(DataNearby.address(["ACCEPT_EULA=Y", "\(name)=Str0ng#Pass"], .sqlserver, port: 1433)))
            #expect(found.user == "sa" && found.password == "Str0ng#Pass" && found.database.isEmpty)
        }
        #expect(DataNearby.address(["ACCEPT_EULA=Y"], .sqlserver, port: 1433) == nil)
    }

    @Test func typesAreRead() {
        func column(_ type: String) -> DataSchema.Column { SQLServerReader.column([.int(1), .string("c"), .string(type), .int(1), .string("")]) }
        #expect(column("bit").kind == .bool && column("datetime2").isZoneless && !column("datetimeoffset").isZoneless && column("money").kind == .number && column("ntext").kind == .text && column("bit").nullable && column("bit").note == nil)
        #expect(DataEngine.sqlserver.readable("a", column("uniqueidentifier")) == "lower(cast(a as nvarchar(36)))" && DataEngine.sqlserver.readable("a", column("nvarchar")) == "a")
        #expect(SQLServerReader.isNewEnough(14, edition: 3) && !SQLServerReader.isNewEnough(13, edition: 3) && SQLServerReader.isNewEnough(12, edition: 5))
    }
}
