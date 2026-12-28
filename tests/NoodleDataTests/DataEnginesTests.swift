import Foundation
import NoodleCore
import Testing
@testable import NoodleData

private let live = ProcessInfo.processInfo.environment
private let others = (live["NOODLE_DATA_OTHERS"] ?? "").split(separator: " ").map(String.init)

/// The same made-up data in every kind of database (`bench/ask-your-data/copy-to.sh`), asked the same things. Postgres is the one that was measured,
/// so the others must give its numbers. Off unless `NOODLE_DATA_OTHERS` names them.
@Suite(.enabled(if: live["NOODLE_DATA_URL"] != nil && !others.isEmpty)) struct DataEnginesTests {
    static let people = #""source": "users", "count": "people""#
    /// What the saved answers do not use.
    static let more = [
        #"{"kind": "numbers", "title": "median", "measures": [{"name": "n", "source": "payments", "count": "median", "field": "payments.amount_cents"}], "by": ["users.country"]}"#,
        #"{"kind": "numbers", "title": "median of an even count", "measures": [{"name": "n", "source": "users", "count": "median", "field": "users.id"}], "by": ["users.platform", "users.is_staff"]}"#,
        #"{"kind": "numbers", "title": "median, one number", "measures": [{"name": "n", "source": "users", "count": "median", "field": "users.id"}, {"name": "m", "source": "users", "count": "rows"}]}"#,
        #"{"kind": "numbers", "title": "average per day", "measures": [{"name": "n", "source": "events", "count": "people", "average_per": "day"}], "period": {"from": "2026-11-01", "to": "2026-11-30"}, "by": ["users.platform"]}"#,
        #"{"kind": "numbers", "title": "average per week", "measures": [{"name": "n", "source": "events", "count": "rows", "average_per": "week"}], "period": {"from": "2026-10-05", "to": "2026-11-29"}}"#,
        #"{"kind": "numbers", "title": "divided", "measures": [{"name": "n", "source": "payments", "count": "average", "field": "payments.amount_cents", "divide_by": {"field": "subscriptions.plan", "values": {"yearly": 12}}}], "per": "month", "period": {"from": "2026-07-01", "to": "2026-11-30"}}"#,
        #"{"kind": "numbers", "title": "compared by country", "measures": [{"name": "n", "source": "users", "count": "rows"}], "by": ["users.country"], "period": {"from": "2026-11-01", "to": "2026-11-30"}, "compare_with": {"from": "2026-10-01", "to": "2026-10-31"}}"#,
        #"{"kind": "numbers", "title": "per day", "measures": [{"name": "n", "source": "events", "count": "people"}, {"name": "p", "source": "payments", "count": "sum", "field": "payments.amount_cents"}], "per": "day", "period": {"from": "2026-10-20", "to": "2026-11-10"}}"#,
        #"{"kind": "numbers", "title": "a day in a condition", "measures": [{"name": "n", "source": "subscriptions", "count": "rows", "where": [{"field": "subscriptions.canceled_at", "op": "more_than", "values": ["2026-11-01"]}]}], "by": ["subscriptions.status", "users.is_staff"]}"#,
        #"{"kind": "numbers", "title": "days between", "measures": [{"name": "n", "source": "subscriptions", "count": "average", "days_from": "users.created_at", "days_to": "subscriptions.started_at"}], "by": ["subscriptions.plan"]}"#,
        #"{"kind": "numbers", "title": "a word with a quote", "measures": [{"name": "n", "source": "habits", "count": "rows", "where": [{"field": "users.email", "op": "is_not", "values": ["it's \\ here", "user7@example.test"]}]}], "by": ["habits.name"]}"#,
        #"{"kind": "numbers", "title": "whole numbers added up", "measures": [{"name": "n", "source": "habits", "count": "sum", "field": "habits.id"}], "by": ["habits.category"]}"#,
        #"{"kind": "numbers", "title": "true as a word", "measures": [{"name": "n", "source": "users", "count": "rows", "where": [{"field": "users.is_staff", "op": "is", "values": ["true"]}, {"field": "users.id", "op": "at_least", "values": ["5"]}]}]}"#,
        #"{"kind": "numbers", "title": "a time of day", "measures": [{"name": "n", "source": "events", "count": "rows", "where": [{"field": "events.created_at", "op": "at_least", "values": ["2026-12-01 09:30"]}]}]}"#,
        #"{"kind": "numbers", "title": "soon after, twice", "measures": [{"name": "n", "source": "users", "count": "people", "where": [{"op": "did", "source": "events", "where": [{"field": "events.name", "op": "is", "values": ["app_open"]}], "times": 3, "within_days": 7}]}], "per": "month", "period": {"from": "2026-07-01", "to": "2026-11-30"}}"#,
        #"{"kind": "numbers", "title": "days to the first payment", "measures": [{"name": "n", "source": "users", "count": "median", "days_from": "users.created_at", "days_to": {"first": {"source": "payments", "where": [{"field": "payments.status", "op": "is", "values": ["succeeded"]}]}}}], "by": ["users.platform"]}"#,
    ]

    private func plans() throws -> [(String, DataPlan)] {
        var plans: [(String, DataPlan)] = []
        for path in (live["NOODLE_DATA_ANSWERS"] ?? "").split(separator: ",") {
            guard case .array(let answers) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: String(path)))) else { continue }
            for answer in answers {
                guard let reply = answer["reply"], case .plan(let plan) = try DataReply(text: String(decoding: JSONEncoder().encode(reply), as: UTF8.self)) else { continue }
                plans.append((plan.title, plan))
            }
        }
        for text in Self.more { let plan = try Shop.plan(text); plans.append((plan.title, plan)) }
        return plans
    }

    /// In three zones: none, half an hour off, and one whose clocks change inside the data.
    @Test(arguments: others) func everyoneGivesTheSameNumbers(_ url: String) async throws {
        let postgres = try DataAddress(live["NOODLE_DATA_URL"] ?? "").reader(), other = try DataAddress(url).reader()
        let (known, schema) = (try await postgres.schema(), try await other.schema())
        var slowest = (Duration.zero, "")
        let copied = try DataAddress(url).kind.isCopied
        for zone in ["UTC", "Asia/Kolkata", "America/New_York"] {
            let clock = DataClock(today: Shop.clock.today, zone: zone), nobody = DataModel { _, _ in "" }
            let (a, b) = (AskData(schema: known, clock: clock, model: nobody, reader: postgres), AskData(schema: schema, clock: clock, model: nobody, reader: other))
            for (title, plan) in try plans() {
                let wanted: [[JSONValue]]
                do { wanted = try await a.run(plan).rows } catch { Issue.record("PostgreSQL, \(title): \(error.localizedDescription)"); continue }
                let began = ContinuousClock.now
                do {
                    let got = try await b.run(plan).rows
                    let took = ContinuousClock.now - began
                    if took > slowest.0 { slowest = (took, title) }
                    let (x, y) = (Self.text(got, copied), Self.text(wanted, copied))
                    #expect(x == y || x.sorted() == y.sorted(), "\(other), \(zone), \(title): got \(x.prefix(3)) of \(x.count), wanted \(y.prefix(3)) of \(y.count)")
                } catch { Issue.record("\(url), \(zone), \(title): \(error.localizedDescription)") }
            }
        }
        print("\(try DataAddress(url).kind.name): slowest \(slowest)")
        await postgres.close()
        await other.close()
    }

    /// Nine digits are kept: engines add up fractions in different orders. Eight where times are kept to the millisecond.
    private static func text(_ rows: [[JSONValue]], _ isShort: Bool = false) -> [String] {
        let format = isShort ? "%.8g" : "%.9g"
        return rows.map { row in row.map { value in value.double.map { String(format: format, $0) } ?? value.int.map { String(format: format, Double($0)) } ?? value.string ?? "-" }.joined(separator: "|") }
    }

    static let odd = [
        #"{"kind": "numbers", "title": "words apart", "measures": [{"name": "n", "source": "reviews", "count": "rows"}], "by": ["reviews.label"]}"#,
        #"{"kind": "numbers", "title": "one word", "measures": [{"name": "n", "source": "reviews", "count": "rows", "where": [{"field": "reviews.label", "op": "is", "values": ["pro"]}]}]}"#,
        #"{"kind": "numbers", "title": "not one word", "measures": [{"name": "n", "source": "reviews", "count": "rows", "where": [{"field": "reviews.label", "op": "is_not", "values": ["pro", "it's"]}]}]}"#,
        #"{"kind": "numbers", "title": "stars", "measures": [{"name": "n", "source": "reviews", "count": "rows"}], "by": ["reviews.stars", "reviews.answer"]}"#,
        #"{"kind": "numbers", "title": "average stars", "measures": [{"name": "n", "source": "reviews", "count": "average", "field": "reviews.stars"}, {"name": "s", "source": "reviews", "count": "sum", "field": "reviews.price"}]}"#,
        #"{"kind": "numbers", "title": "middle price", "measures": [{"name": "n", "source": "reviews", "count": "median", "field": "reviews.price"}]}"#,
        #"{"kind": "numbers", "title": "middle price by word", "measures": [{"name": "n", "source": "reviews", "count": "median", "field": "reviews.price"}], "by": ["reviews.label"]}"#,
        #"{"kind": "numbers", "title": "long id", "measures": [{"name": "n", "source": "reviews", "count": "rows", "where": [{"field": "reviews.big", "op": "is", "values": ["1234567890123456789"]}]}]}"#,
        #"{"kind": "numbers", "title": "not the long id", "measures": [{"name": "n", "source": "reviews", "count": "rows", "where": [{"field": "reviews.big", "op": "is_not", "values": ["1234567890123456789"]}]}]}"#,
        #"{"kind": "numbers", "title": "up to an edge", "measures": [{"name": "n", "source": "reviews", "count": "rows", "where": [{"field": "reviews.created_at", "op": "at_most", "values": ["2026-12-01 09:30"]}]}]}"#,
        #"{"kind": "numbers", "title": "after an edge", "measures": [{"name": "n", "source": "reviews", "count": "rows", "where": [{"field": "reviews.created_at", "op": "more_than", "values": ["2026-12-01 09:30"]}]}]}"#,
        #"{"kind": "numbers", "title": "old months", "measures": [{"name": "n", "source": "reviews", "count": "rows"}], "per": "month"}"#,
        #"{"kind": "numbers", "title": "old weeks", "measures": [{"name": "n", "source": "reviews", "count": "rows"}], "per": "week"}"#,
        #"{"kind": "numbers", "title": "old days", "measures": [{"name": "n", "source": "reviews", "count": "rows"}], "per": "day"}"#,
        #"{"kind": "numbers", "title": "1950", "measures": [{"name": "n", "source": "reviews", "count": "rows"}], "period": {"from": "1950-05-01", "to": "1950-07-31"}}"#,
        #"{"kind": "numbers", "title": "joined by month", "measures": [{"name": "n", "source": "reviews", "count": "rows", "time_field": "reviews.joined"}], "per": "day"}"#,
        #"{"kind": "numbers", "title": "days since joining", "measures": [{"name": "n", "source": "reviews", "count": "min", "days_from": "reviews.joined", "days_to": {"first": {"source": "visits"}}, "where": [{"field": "reviews.joined", "op": "at_least", "values": ["1970-01-01"]}]}], "by": ["reviews.id"]}"#,
        #"{"kind": "numbers", "title": "visits a day", "measures": [{"name": "n", "source": "visits", "count": "rows"}], "per": "day"}"#,
        #"{"kind": "numbers", "title": "visits in a period", "measures": [{"name": "n", "source": "visits", "count": "people"}], "period": {"from": "2026-12-11", "to": "2026-12-18"}, "compare_with": {"from": "2026-12-01", "to": "2026-12-08"}}"#,
        #"{"kind": "retention", "title": "back within a week", "start": {"source": "reviews", "time_field": "reviews.joined"}, "back": {"source": "visits"}, "from_day": 0, "to_day": 6}"#,
    ]

    /// The database `odd` beside each one (`bench/ask-your-data/odd-cases.sh`).
    @Test(arguments: others) func oddValuesCountTheSame(_ url: String) async throws {
        // These hold one set of data each, so the odd one is a run of its own.
        if ["dynamodb", "elasticsearch", "opensearch", "redis"].contains(where: url.hasPrefix), live["NOODLE_DATA_ODD"] == nil { return }
        func odd(_ text: String) throws -> any DataReader { try DataAddress(text.replacingOccurrences(of: "/plume", with: "/odd")).reader() }
        let postgres = try odd(live["NOODLE_DATA_URL"] ?? ""), other = try odd(url)
        let (known, schema) = (try await postgres.schema(), try await other.schema())
        for zone in ["UTC", "Asia/Kolkata", "America/New_York", "Pacific/Auckland"] {
            let clock = DataClock(today: Shop.clock.today, zone: zone), nobody = DataModel { _, _ in "" }
            let (a, b) = (AskData(schema: known, clock: clock, model: nobody, reader: postgres), AskData(schema: schema, clock: clock, model: nobody, reader: other))
            for text in Self.odd {
                let plan = try Shop.plan(text)
                do {
                    let (wanted, got) = (Self.text(try await a.run(plan).rows).sorted(), Self.text(try await b.run(plan).rows).sorted())
                    #expect(got == wanted, "\(url), \(zone), \(plan.title): got \(got), wanted \(wanted)")
                } catch { Issue.record("\(url), \(zone), \(plan.title): \(error.localizedDescription)") }
            }
        }
        await postgres.close()
        await other.close()
    }

    @Test(arguments: others) func theTablesAreDescribedTheSame(_ url: String) async throws {
        let postgres = try DataAddress(live["NOODLE_DATA_URL"] ?? "").reader(), other = try DataAddress(url).reader()
        let (known, schema) = (try await postgres.schema(), try await other.schema())
        #expect(schema.people == known.people && schema.tables.map(\.name) == known.tables.map(\.name))
        for (a, b) in zip(known.tables, schema.tables) {
            #expect(a.rows == b.rows && a.time == b.time && a.key == b.key, "\(a.name): \(b)")
            #expect(Set(a.parents.map { "\($0.table) \($0.column) \($0.key)" }) == Set(b.parents.map { "\($0.table) \($0.column) \($0.key)" }), "\(a.name): \(b.parents)")
            // Documents keep no order.
            #expect(Set(a.columns.map(\.name)).isSubset(of: b.columns.map(\.name)), "\(a.name): \(b.columns.map(\.name))")
            for x in a.columns { guard let y = b.column(x.name) else { continue }; #expect(x.kind == y.kind && Set(x.values ?? []) == Set(y.values ?? []), "\(a.name).\(x.name): \(x) and \(y)") }
        }
        #expect(!schema.description.contains("example.test"))
        await postgres.close()
        await other.close()
    }

    @Test(arguments: others) func nothingCanBeWritten(_ url: String) async throws {
        let reader = try DataAddress(url).reader()
        for sql in ["delete from users", "drop table users", "create table noodle_was_here (a int)", "select 1; delete from users", "insert into users (id) values (99999)", "drop table events", "truncate table events", "alter table events add x int", "update users set country = 'XX'"] {
            // A second statement is either refused or never looked at.
            _ = try? await reader.rows(sql, limit: 5, seconds: 5)
        }
        #expect(try await reader.rows("select count(*), sum(case when country = 'XX' then 1 else 0 end) from users").first == [.int(6000), .int(0)])
        #expect(try await reader.schema().tables.count == 5)
        await reader.close()
    }

    @Test(arguments: others) func aSlowQuestionStopsAndTheNextOneWorks(_ url: String) async throws {
        let reader = try DataAddress(url).reader(), slow = "select count(*) from events a, events b, events c where a.id + b.id + c.id = 7"
        await #expect(throws: DataRefusal.self) { try await reader.rows(slow, limit: 1, seconds: 1) }
        #expect(try await reader.rows("select 1") == [[.int(1)]])
        let began = ContinuousClock.now, asked = Task { try await reader.rows(slow, limit: 1, seconds: 15) }
        try await Task.sleep(for: .milliseconds(400))
        asked.cancel()
        await #expect(throws: CancellationError.self) { try await asked.value }
        #expect(try await reader.rows("select 2") == [[.int(2)]])
        #expect(ContinuousClock.now - began < .seconds(6))
        await reader.close()
    }

    /// Stopped while the documents are on their way, not while they are counted.
    @Test(arguments: others.filter { (try? DataAddress($0).kind.isCopied) == true }) func aCopyStopsHalfwayAndTheNextOneWorks(_ url: String) async throws {
        let reader = try DataAddress(url).reader(), sql = "select count(*) c0, count(name) c1 from events"
        _ = try await reader.schema()
        for wait in [5, 60, 200] {
            let began = ContinuousClock.now, asked = Task { try await reader.rows(sql) }
            try await Task.sleep(for: .milliseconds(wait))
            asked.cancel()
            await #expect(throws: CancellationError.self) { try await asked.value }
            #expect(ContinuousClock.now - began < .seconds(2))
        }
        let counted = try await PostgresReader(DataAddress(live["NOODLE_DATA_URL"] ?? "")).rows(sql)
        #expect(try await reader.rows(sql) == counted)
        await reader.close()
    }

    /// A login that may not choose settings cannot be trusted with the numbers, and is told so.
    @Test(.enabled(if: live["NOODLE_DATA_STRICT"] != nil)) func aLoginWithoutSettingsIsRefused() async throws {
        await #expect(throws: DataRefusal("ClickHouse refused the settings Noodle needs to read safely. Use a login with SELECT rights that allows readonly = 1.")) {
            try await DataAddress(live["NOODLE_DATA_STRICT"] ?? "").reader().schema()
        }
    }

    @Test(arguments: others) func loginsAreJudgedAndRefusedPlainly(_ url: String) async throws {
        let reader = try DataAddress(url).reader()
        // AWS and OpenSearch do not say what a login may do.
        let isSilent = url.hasPrefix("dynamodb") || url.hasPrefix("opensearch://") && url.contains("@")
        #expect(try await reader.canWrite() == (isSilent ? nil : !["noodle_reader", "careful", "sqlite"].contains(where: url.contains)))
        await reader.close()
        // DynamoDB Local takes any key.
        if url.hasPrefix("dynamodb") { return }
        guard let user = try? DataAddress(url).user, !user.isEmpty, var parts = URLComponents(string: url) else { return }
        (parts.user, parts.password) = (user, "wrong")
        await #expect(throws: DataRefusal("The database refused this user name or password.")) { try await DataAddress(parts.string ?? "").reader().schema() }
        (parts.user, parts.password, parts.port) = (user, nil, 1)
        await #expect(throws: DataRefusal("Could not connect to 127.0.0.1 on port 1. Check the address and that the database is running.")) { try await DataAddress(parts.string ?? "").reader().schema() }
    }
}
