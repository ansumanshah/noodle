import Foundation
import NoodleCore
import Testing
@testable import NoodleData

/// A small shop, enough for every kind of question.
enum Shop {
    static func column(_ name: String, _ type: String, _ kind: DataSchema.Column.Kind, values: [String]? = nil) -> DataSchema.Column {
        var column = DataSchema.Column(name: name, type: type, kind: kind)
        column.values = values
        return column
    }
    static let schema: DataSchema = {
        var users = DataSchema.Table(schema: "public", relation: "users", columns: [
            column("id", "integer", .number), column("email", "text", .text), column("country", "text", .text, values: ["IN", "US"]), column("created_at", "time", .time)], rows: 900)
        users.time = "created_at"
        var payments = DataSchema.Table(schema: "public", relation: "payments", columns: [
            column("id", "integer", .number), column("user_id", "integer", .number), column("amount_cents", "integer", .number), column("currency", "text", .text, values: ["USD"]),
            column("status", "text", .text, values: ["succeeded", "failed"]), column("created_at", "time", .time)], rows: 400)
        payments.time = "created_at"
        payments.parents = [.init(table: "users", column: "user_id", key: "id")]
        return DataSchema(tables: [payments, users], people: "users")
    }()
    static let clock: DataClock = { (try? DataDay("2026-12-20")).map { DataClock(today: $0, zone: "UTC") } ?? .now() }()

    static func plan(_ json: String) throws -> DataPlan {
        guard case .plan(let plan) = try DataReply(text: json) else { throw DataRefusal("not choices") }
        return plan
    }
    static func sql(_ json: String) throws -> String { try DataQuery(plan(json), schema: schema, clock: clock).sql }
    static func refusal(_ json: String) -> String? {
        do { _ = try sql(json); return nil } catch { return (error as? DataRefusal)?.message ?? "another error" }
    }
}

@Suite struct DataPlanTests {
    private func numbers(_ measure: String, _ rest: String = "") -> String { "{\"kind\": \"numbers\", \"title\": \"t\", \"measures\": [\(measure)]\(rest)}" }

    /// The prototype once ignored a period written inside a measure and answered for all time.
    @Test func aSettingInTheWrongPlaceIsRefusedNotIgnored() {
        let said = Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows", "period": {"from": "2026-11-01", "to": "2026-11-30"}}"#))
        #expect(said?.hasPrefix("period is not a setting of measure") == true)
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows", "where": [{"field": "users.country", "op": "is", "values": ["IN"], "within_days": 7}]}"#)) != nil)
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows"}"#, #", "colour": "red""#)) != nil)
    }

    @Test func wrongFieldsValuesAndDatesAreRefusedWithWhatWouldWork() {
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "orders", "count": "rows"}"#)) == "there is no table orders; tables: payments, users")
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows", "where": [{"field": "users.country", "op": "is", "values": ["India"]}]}"#))
            == "users.country is never India; its values: IN, US")
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows"}"#, #", "period": {"from": "2026-02-30", "to": "2026-03-01"}"#)) == "2026-02-30 is not a date like 2026-12-01")
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "sum", "field": "users.email"}"#)) == "users.email is not a number")
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows", "where": [{"field": "payments.status", "op": "is", "values": ["failed"]}]}"#)) != nil)
    }

    @Test func textFromTheModelCannotLeaveItsQuotes() throws {
        let sql = try Shop.sql(numbers(#"{"name": "x\"; drop table users; --", "source": "users", "count": "rows", "where": [{"field": "users.email", "op": "is", "values": ["a'; drop table users; --"]}]}"#))
        #expect(sql.contains("'a''; drop table users; --'"))
        #expect(!sql.contains("x\""), "names are for people and never reach the SQL")
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users\" ; drop table users; --", "count": "rows"}"#)) != nil)
        #expect(Shop.refusal(numbers(#"{"name": "n", "source": "users", "count": "rows"}"#, #", "by": ["users.id) from users; --"]"#)) != nil)
    }

    @Test func moneyIsShownInWholeUnitsWithItsCurrency() throws {
        let plan = try Shop.plan(numbers(#"{"name": "Revenue", "source": "payments", "count": "sum", "field": "payments.amount_cents"}"#, #", "by": ["users.country"]"#))
        let query = try DataQuery(plan, schema: Shop.schema, clock: Shop.clock)
        #expect(query.columns == [.init(title: "country", kind: .group), .init(title: "Revenue", kind: .money("USD"))])
        #expect(query.sql.contains("/ 100.0"))
    }

    @Test(arguments: [
        (#""period": {"from": "2026-12-01", "to": "2026-12-20"}"#, ["Includes today, which is not over yet."]),
        (#""period": {"from": "2026-12-01", "to": "2026-12-19"}, "compare_with": {"from": "2026-11-01", "to": "2026-11-30"}"#, ["Compares 19 days with 30 days."]),
        (#""period": {"from": "2026-11-01", "to": "2026-11-30"}, "compare_with": {"from": "2026-10-01", "to": "2026-10-31"}"#, []),
        (#""per": "month""#, ["The last month is not over yet."]),
        (#""per": "week", "period": {"from": "2026-11-02", "to": "2026-12-13"}"#, []),
        (#""per": "month", "period": {"from": "2026-10-01", "to": "2026-11-15"}"#, ["The last month is not a full one."]),
    ]) func unfinishedPeriodsAreSaidOutLoud(_ settings: String, _ notes: [String]) throws {
        #expect(try Shop.plan(numbers(#"{"name": "n", "source": "users", "count": "rows"}"#, ", " + settings)).warnings(Shop.clock) == notes)
    }

    @Test func aWeekThatEndedYesterdayIsOver() throws {
        let monday = DataClock(today: try DataDay("2026-12-21"), zone: "UTC")
        let plan = try Shop.plan(numbers(#"{"name": "n", "source": "users", "count": "rows"}"#, #", "per": "week", "period": {"from": "2026-11-02", "to": "2026-12-20"}"#))
        #expect(plan.warnings(monday).isEmpty)
    }

    /// The days that are summed are the days it is divided by.
    @Test func anAveragePerDayLeavesTodayOutOnBothSides() throws {
        let average = #"{"name": "n", "source": "users", "count": "rows", "average_per": "day"}"#
        let sql = try Shop.sql(numbers(average, #", "period": {"from": "2026-12-14", "to": "2026-12-20"}"#))
        #expect(sql.contains("sum(w) / 6 ") && !sql.contains("2026-12-21"))
        #expect(Shop.refusal(numbers(average, #", "per": "month", "period": {"from": "2026-10-01", "to": "2026-12-19"}"#))?.contains("average_per") == true)
    }

    /// Prices kept as whole numbers: 79 a year is 6.58 a month, not 6.
    @Test func dividingWholeNumbersKeepsTheFraction() throws {
        let monthly = #"{"name": "n", "source": "payments", "count": "average", "field": "users.id", "divide_by": {"field": "payments.status", "values": {"failed": 12}}}"#
        #expect(try Shop.sql(numbers(monthly, "")).contains("1.0 * ("))
    }

    @Test func aLimitNeverCutsWeeks() throws {
        let measure = #"{"name": "n", "source": "users", "count": "rows"}"#
        #expect(try !Shop.sql(numbers(measure, #", "per": "week", "by": ["users.country"], "limit": 5"#)).contains("limit 5"))
        #expect(try Shop.sql(numbers(measure, #", "by": ["users.country"], "limit": 5"#)).contains("limit 5"))
    }

    @Test func namesOfPeopleArePersonalOnlyWherePeopleAre() {
        #expect(DataSchema.isPersonal("name", in: "customers") && DataSchema.isPersonal("name", in: "sales_reps") && !DataSchema.isPersonal("name", in: "plans"))
    }

    @Test func daysAndWeeksFollowTheCalendar() throws {
        let day = try DataDay("2026-12-20")
        #expect(day.start(of: .week).text == "2026-12-14" && day.end(of: .week).text == "2026-12-20")
        #expect(day.start(of: .month).text == "2026-12-01" && day.end(of: .month).text == "2026-12-31")
        #expect(try DataDay("2028-02-28").adding(1).text == "2028-02-29")
        let late = Date(timeIntervalSince1970: 1_797_795_000)   // 20 December 2026, 19:30 UTC
        #expect(DataDay.today(in: .gmt, now: late).text == "2026-12-20")
        #expect(try DataDay.today(in: #require(TimeZone(identifier: "Asia/Kolkata")), now: late).text == "2026-12-21")
    }
}

@Suite struct AskDataTests {
    private actor Heard {
        var systems: [String] = [], talks: [[DataMessage]] = []
        func add(_ system: String, _ talk: [DataMessage]) { systems.append(system); talks.append(talk) }
    }
    private func ask(_ replies: [String], _ heard: Heard) -> AskData {
        AskData(schema: Shop.schema, clock: Shop.clock, model: DataModel { system, talk in
            await heard.add(system, talk)
            return replies[min(talk.count / 2, replies.count - 1)]
        }, rows: { sql, _ in
            sql.contains(" as c1") ? [[.string("IN"), .int(4242)]] : [[.int(4242)]]
        })
    }
    private let good = #"{"kind": "numbers", "title": "Sign-ups", "measures": [{"name": "Sign-ups", "source": "users", "count": "rows"}]}"#

    @Test func aMistakeIsCorrectedOnceThenSaidPlainly() async throws {
        let heard = Heard()
        guard case .answer(let answer) = try await ask([#"{"kind": "numbers", "measures": []}"#, good], heard).ask("how many?") else { Issue.record("no answer"); return }
        #expect(answer.rows == [[.int(4242)]])
        #expect(await heard.talks.last?.last?.text.contains("give one to four measures") == true)
        await #expect(throws: DataRefusal.self) { try await ask(["{}"], Heard()).ask("how many?") }
        #expect(try await ask([#"{"kind": "cannot_answer", "why": "No crash data."}"#], Heard()).ask("crashes?") == .cannotAnswer("No crash data."))
    }

    /// Changing a choice asks the database only, and no result ever reaches the model.
    @Test func resultsNeverReachTheModel() async throws {
        let heard = Heard(), data = ask([good], heard)
        guard case .answer(var answer) = try await data.ask("how many?") else { Issue.record("no answer"); return }
        answer.plan.by = [.field("users.country")]
        let grouped = try await data.run(answer.plan)
        #expect(grouped.rows == [[.string("IN"), .int(4242)]])
        let sent = await (heard.systems + heard.talks.flatMap { $0.map(\.text) })
        #expect(await heard.talks.count == 1)
        #expect(!sent.contains { $0.contains("4242") })
    }

    @Test func theRequestAsksTheMeasuredModelAndErrorsArePlain() throws {
        let request = try DataModel.request(system: "s", messages: [.init(role: .user, text: "q")], key: "sk-ant-test-0000000000")
        let body = try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody))
        #expect(body["model"]?.string == "claude-sonnet-5-6" && request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test-0000000000")
        #expect(!String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("sk-ant"))
        #expect(try DataModel.read(Data(#"{"stop_reason": "end_turn", "content": [{"type": "thinking", "thinking": ""}, {"type": "text", "text": "{}"}]}"#.utf8), status: 200) == "{}")
        #expect(throws: DataRefusal("Anthropic did not accept this API key.")) { try DataModel.read(Data(), status: 401) }
        #expect(throws: DataRefusal("Your Anthropic account has no credit left.")) {
            try DataModel.read(Data(#"{"error": {"message": "Your credit balance is too low"}}"#.utf8), status: 400)
        }
        #expect(throws: DataRefusal.self) { try DataModel.read(Data(#"{"stop_reason": "refusal", "content": []}"#.utf8), status: 200) }
    }
}

@Suite struct DataAddressTests {
    @Test func addressesAreReadAndNeverShowThePassword() throws {
        let address = try DataAddress(" postgres://reader:p%40ss@db.example.com/shop?sslmode=require ")
        #expect(address.password == "p@ss" && address.port == 5432 && address.database == "shop" && address.encryption == .unverified)
        #expect("\(address)" == "shop on db.example.com" && !String(reflecting: address).contains("p@ss"))
        #expect(try DataAddress("postgresql://me@db.example.com:6543/shop").encryption == .verified)
        #expect(try DataAddress("postgres://me@localhost/shop").encryption == .off)
    }
    @Test func everyEngineHasItsOwnAddress() throws {
        let mysql = try DataAddress("mysql://me:p%40ss@db.example.com/shop")
        #expect(mysql.kind == .mysql && mysql.port == 3306 && mysql.password == "p@ss" && mysql.encryption == .verified)
        #expect(try DataAddress("mysql://me@db.example.com/shop?ssl-mode=REQUIRED").encryption == .unverified)
        #expect(try DataAddress("mariadb://me@127.0.0.1/shop").encryption == .off)
        let house = try DataAddress("clickhouse://db.example.com")
        #expect(house.kind == .clickhouse && house.user == "default" && house.database == "default" && house.port == 8443)
        #expect(try DataAddress("clickhouse://me@localhost/shop").port == 8123)
        let file = FileManager.default.temporaryDirectory.appending(path: "noodle data \(UUID().uuidString).db")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for text in [file.path(percentEncoded: false), "sqlite://" + file.path(percentEncoded: true), file.absoluteString] {
            let address = try DataAddress(text)
            #expect(address.kind == .sqlite && address.database == file.path(percentEncoded: false) && "\(address)" == file.lastPathComponent)
        }
    }
    @Test func aProvidersCertificateIsCheckedNotSkipped() throws {
        #expect(try DataAddress("postgres://me@db.example.com/shop?sslmode=require&sslrootcert=/etc/ssl/cert.pem").encryption == .verified)
        #expect(throws: DataRefusal("There is no certificate file at /nowhere.pem.")) { try DataAddress("postgres://me@db.example.com/shop?sslrootcert=/nowhere.pem") }
    }
    @Test(arguments: ["", "shop", "redis://me@host/shop", "postgres://host/shop", "mysql://me:x@db.example.com/shop?ssl-mode=DISABLED", "sqlite:///nowhere/app.db", "sqlite:app.db", "/tmp", "postgres://me:x@db.example.com/shop?sslmode=disable"]) func otherAddressesAreRefused(_ text: String) {
        #expect(throws: DataRefusal.self) { try DataAddress(text) }
    }
    @Test func anotherDatabaseKeepsTheServerAndTheLogin() throws {
        func chosen(_ text: String, _ name: String) throws -> DataAddress { try DataAddress(text).choosing(name) }
        #expect(try chosen("mysql://me:p%40%2F@localhost:5", "shop").text == "mysql://me:p%40%2F@localhost:5/shop")
        let odd = try chosen("postgres://me@db.example.com/old?sslmode=require", "my shop/2")
        #expect(odd.database == "my shop/2" && odd.host == "db.example.com" && odd.encryption == .unverified)
        // MongoDB signs in beside the data, so naming a database must not move the login.
        let mongo = try chosen("mongodb://me:x@one:1,two:2", "shop")
        #expect(mongo.database == "shop" && mongo.loginDatabase == "admin" && mongo.hosts.count == 2)
        #expect(try chosen("mongodb://me:x@localhost/old", "shop").loginDatabase == "old" && chosen("mongodb://me:x@localhost/?authSource=people", "shop").loginDatabase == "people")
    }
}

@Suite struct DataSchemaTests {
    @Test func peopleTimesAndLinksAreGuessed() {
        var tables = [
            DataSchema.Table(schema: "public", relation: "User", columns: [Shop.column("id", "text", .text), Shop.column("createdAt", "time", .time)], rows: 10),
            DataSchema.Table(schema: "public", relation: "accounts", columns: [Shop.column("id", "text", .text), Shop.column("userId", "text", .text)], rows: 10),
        ]
        DataSchema.addLinksByName(&tables)
        #expect(tables[1].parents == [.init(table: "User", column: "userId", key: "id")])
        #expect(DataSchema.guessPeople(tables) == "User")
        #expect(DataSchema.guessTime(tables[0].columns) == "createdAt")
        #expect(DataSchema.guessTime([Shop.column("updated_at", "time", .time)]) == nil)
    }
    @Test(arguments: ["service_api_key", "appAccessKey", "product.private.key", "plan_signing_key", "eventKeyId", "serviceKey", "product_key"])
    func aLabelPrefixDoesNotMakeAKeyPublic(_ column: String) { #expect(DataSchema.isPersonal(column)) }

    @Test(arguments: ["email", "phone_number", "firstName", "ip", "password_hash", "shipping_address", "surname", "created_by", "assignedTo", "sales_rep", "doctor_name", "sales_name",
                      "therapist", "nurses", "attorney", "fname", "tel", "access_key", "licenseKey", "pwd", "pin", "credentials"]) func personalColumnsAreNeverRead(_ name: String) { #expect(DataSchema.isPersonal(name)) }
    @Test(arguments: ["country", "plan", "status", "platform", "signup_source", "plan_name", "eventName", "name", "report_type", "event_key", "plan_key"]) func ordinaryColumnsAre(_ name: String) { #expect(!DataSchema.isPersonal(name)) }
}
