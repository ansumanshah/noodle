import Foundation
@testable import NoodleCore
import NoodleData
import SwiftUI
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataTests {
    static let text = "postgres://reader:hidden@localhost/plume"
    static let key = "sk-ant-made-up-0000000000000000"
    actor Log {
        var sql: [String] = [], questions: [String] = []
        func rows(_ text: String) -> [[JSONValue]] {
            sql.append(text)
            guard text.contains(" as c1") else { return [[.int(42)]] }
            let group = text.contains("country") ? "IN" : "2026-12-14"
            return [[.string(group), .int(42)]]
        }
        func asked(_ messages: [DataMessage]) { questions.append(messages.map(\.text).joined()) }
    }
    fileprivate nonisolated static let signups = #"{"kind": "numbers", "title": "Sign-ups", "measures": [{"name": "Sign-ups", "source": "users", "count": "rows", "where": [{"field": "users.is_staff", "op": "is", "values": [false]}]}], "period": {"from": "2026-11-20", "to": "2026-12-19"}}"#

    func store(_ log: Log, reply: String = signups, secrets: ToolServerSecrets = .memory(), refusing: String? = nil) -> DataStore {
        DataStore(secrets: secrets, outside: .init(connect: { _ in
            if let refusing { throw DataRefusal(refusing) }
            return (await DataDemo.schema, true, { sql, _ in await log.rows(sql) })
        }, model: DataModel { _, messages in await log.asked(messages); return reply }), clock: { DataDemo.clock })
    }

    @Test func theFirstChatQuestionAsksForAKeyInTheWorkspace() async throws {
        let data = store(Log())
        try await data.connect(Self.text, key: "")
        data.chat.text = "How many people?"
        data.askInChat()
        #expect(data.asksForKey)
        #expect(data.chat.turns.isEmpty)
        try data.saveKeyAndContinue(Self.key)
        await data.chat.settle()
        let turn = try #require(data.chat.turns.first)
        #expect(turn.answer != nil && data.answer == nil && !data.asksForKey)
        #expect(turn.steps.map(\.phase) == [.planning, .reading])
        #expect(turn.steps.allSatisfy { ($0.elapsed ?? .seconds(-1)) >= .zero })
    }

    @Test func aShortRowCannotCrashAnOverviewTile() throws {
        var ranking = DataDemo.overview[2]
        ranking.rows = [[.string("IN"), .int(10)], [.string("US")]]
        var weekly = try #require(DataDemo.weekly)
        weekly.rows = [[.string("2026-12-14")]]
        for answer in [ranking, weekly] {
            let tile = DataTile(answer: answer, clock: DataDemo.clock) { Issue.record("Opened an incomplete result") }
            ViewText(tile, "Short row").expect(shows: ["Incomplete result"])
        }
    }

    @Test func aRefusalHasNoDatabaseStep() async throws {
        let data = store(Log(), reply: "{}")
        try await data.connect(Self.text, key: Self.key)
        data.chat.text = "Which plan?"
        data.askInChat()
        await data.chat.settle()
        let turn = try #require(data.chat.turns.first)
        #expect(turn.problem != nil && turn.steps.count == 1 && turn.steps.first?.elapsed != nil)
    }

    @Test func demoQuestionsNeverReachAModelOrAskForAKey() async throws {
        let log = Log()
        let demo = DataStore(secrets: .memory(), outside: .init(connect: { _ in
            Issue.record("The demo tried to connect")
            throw CancellationError()
        }, model: DataModel { _, messages in await log.asked(messages); return "{}" }), demo: true)
        demo.fill(address: try DataAddress("postgres://reader@localhost/shop"), schema: DataDemo.schema, answer: nil,
                  asked: nil, overview: [], trend: nil, chosen: nil, rows: { _, _ in Issue.record("The demo tried to read"); return [] })
        let question = "Which plan?"
        demo.chat.text = question
        demo.askInChat()
        await demo.chat.settle()
        demo.question = question
        demo.ask()
        await demo.settle()
        #expect(await log.questions.isEmpty)
        #expect(!demo.asksForKey && demo.chat.text == question && demo.chat.turns.isEmpty)
        #expect(demo.question == question && demo.work == nil)
    }

    @Test func aBlockedDatabaseNeverAsksForAKey() async throws {
        let log = Log(), data = store(log)
        try await data.connect(Self.text, key: "")
        await data.settle()
        data.workspace.open("payments")
        let browser = try #require(data.workspace.current?.browser)
        await browser.settle()
        var policy = CompanySettings()
        policy.allowedDatabases = []
        CompanySettings.$testing.withValue(policy) {
            data.question = "How many people?"
            data.ask()
            #expect(!data.asksForKey && data.problem != nil)
            data.asksForKey = false
            data.problem = nil
            data.chat.text = "How many people?"
            data.askInChat()
            #expect(!data.asksForKey && data.problem != nil)
            data.asksForKey = false
            data.problem = nil
            browser.words = "over 50 dollars"
            data.find(in: browser)
            #expect(!data.asksForKey && data.problem != nil)
        }
        #expect(await log.questions.isEmpty)
    }

    @Test func turningOffCloudAIStopsAPendingKeySaveButKeepsLocalFilters() async throws {
        let log = Log(), data = store(log)
        try await data.connect(Self.text, key: "")
        await data.settle()
        data.workspace.open("payments")
        let browser = try #require(data.workspace.current?.browser)
        await browser.settle()
        data.chat.text = "Which plan?"
        data.askInChat()
        try #require(data.asksForKey)
        var policy = CompanySettings()
        policy.isCloudAIOff = true
        await CompanySettings.$testing.withValue(policy) {
            let hidden = ["Anthropic API key", "Save and Ask", "Replace…", "Save Key"]
            ViewText(DataConnectSheet(store: data), "Managed connect").expect(shows: ["Keychain so you can reconnect"], hides: hidden)
            ViewText(DataDetailsSheet(store: data), "Managed database").expect(hides: hidden)
            ViewText(DataKeySheet(store: data), "Managed question").expect(hides: hidden)
            #expect(throws: CompanyRefusal.cloudAI) { try data.saveKeyAndContinue(Self.key) }
            #expect(!data.hasKey && data.chat.turns.isEmpty)
            browser.words = "failed"
            data.find(in: browser)
            await browser.settle()
            #expect(browser.browse?.conditions.map(\.summary) == ["status is failed"])
        }
        #expect(await log.questions.isEmpty)
    }

    @Test func aBlockedDatabaseDoesNotSendItsSchema() async throws {
        let log = Log(), data = store(log)
        try await data.connect(Self.text, key: Self.key)
        var policy = CompanySettings()
        policy.allowedDatabases = []
        await CompanySettings.$testing.withValue(policy) {
            ViewText(DataDetailsSheet(store: data), "Blocked details").expect(hides: ["What Claude is told about your data", "users.country", "payments.amount_cents"])
            ViewText(DataChatView(store: data), "Blocked chat").expect(hides: ["Preview what’s sent", "Anthropic"])
            ViewText(DataRequestPreview(store: data, source: .chat), "Blocked preview").expect(hides: ["users.country", "payments.amount_cents"])
            data.chat.text = "How many people?"
            data.askInChat()
            await data.chat.settle()
            data.question = "How many signups?"
            data.ask()
            await data.settle()
            data.workspace.open("users")
            if let browser = data.workspace.current?.browser {
                browser.words = "show the newest five people"
                _ = browser.find(hasKey: true)
                await browser.settle()
            }
        }
        #expect(await log.questions.isEmpty)
    }

    @Test func aDatabaseIsSavedOnlyOnceItAnswered() async throws {
        let secrets = ToolServerSecrets.memory()
        let bad = store(Log(), secrets: secrets, refusing: "The database refused this user name or password.")
        await #expect(throws: DataRefusal.self) { try await bad.connect(Self.text, key: Self.key) }
        #expect(bad.address == nil && !bad.hasKey && store(Log(), secrets: secrets).address == nil)
        await #expect(throws: (any Error).self) { try await store(Log(), secrets: secrets).connect(Self.text, key: "sk-proj-another-company-000000") }

        let good = store(Log(), secrets: secrets)
        try await good.connect(Self.text, key: Self.key)
        #expect(good.hasKey && good.canWrite == true && good.schema?.people == "users")
        #expect(throws: (any Error).self) { try good.saveKey("sk-proj-another-company-000000") }
        try good.saveKey(Self.key + "1")
        #expect(secrets.load(TasksStore.keyID(.claude))["key"] == Self.key + "1")
        good.setPeople("payments")
        let again = store(Log(), secrets: secrets)
        await again.open()
        #expect(again.schema?.people == "payments")
        again.disconnect()
        #expect(again.address == nil && again.hasKey && store(Log(), secrets: secrets).address == nil)
    }

    @Test func aClickAsksTheDatabaseAndNotClaude() async throws {
        let log = Log(), store = store(log)
        try await store.connect(Self.text, key: Self.key)
        store.question = "how many signups?"
        store.ask()
        await store.settle()
        #expect(store.answer?.rows == [[.int(42)]] && store.asked == "how many signups?" && store.work == nil)
        store.change { $0.setPeriod(DataPeriodChoice.lastMonth.period(DataDemo.clock)) }
        await store.settle()
        store.change { $0.setPeriod(DataPeriodChoice.lastMonth.period(DataDemo.clock)) }   // nothing new to ask
        await store.settle()
        let questions = await log.questions, sql = await log.sql
        #expect(questions.count == 1 && sql.filter { !$0.contains("date_trunc") && !$0.contains("country") }.count == 2)
        #expect(sql.last?.contains("2026-11-01") == true)
    }

    @Test func aRefusalOrAStopLeavesThePageUsable() async throws {
        let log = Log(), store = store(log, reply: #"{"kind": "cannot_answer", "why": "There is no crash data."}"#)
        try await store.connect(Self.text, key: Self.key)
        store.question = "crashes?"
        store.ask()
        store.stop()
        await store.settle()
        #expect(store.chosen == nil && store.unanswered == nil && store.work == nil && store.problem == nil)
        store.ask()
        await store.settle()
        #expect(store.unanswered == "There is no crash data." && store.answer == nil)
        store.show(try #require(store.starters.first), readyMade: true)
        await store.settle()
        #expect(store.unanswered == nil && store.answer != nil && store.question.isEmpty)
    }

    @Test func numbersReadAsPeopleWriteThem() {
        #expect(DataFormat.text(.double(1866.714), .money("USD")).contains("1,866.71"))
        #expect(DataFormat.text(.double(13.592), .percent) == "13.6%")
        #expect(DataFormat.text(.double(4.918), .change) == "+4.9%")
        #expect(DataFormat.text(.null, .count) == "–" && DataFormat.text(.int(12_345), .count) == "12,345")
        #expect(DataFormat.period(DataPeriod(from: "2026-11-20", to: "2026-12-19"), DataDemo.clock) == "Last 30 days")
    }

    @Test func aCopiedTableOpensSafelyInASpreadsheet() throws {
        var answer = try #require(DataDemo.weekly)
        answer.rows = [[.string("2026-12-14"), .string("=HYPERLINK(\"x\")"), .int(3)]]
        #expect(DataFormat.csv(answer) == "week,\"'=HYPERLINK(\"\"x\"\")\"\n2026-12-14,3\n")
    }

    @Test func aSplitOverTimeGetsAColumnForEachGroup() throws {
        let table = DataFormat.table(try #require(DataDemo.weekly))
        #expect(table.columns.map(\.title) == ["week", "android", "ios", "web"] && table.rows.count == 8)
        #expect(table.rows.first == [.string("2026-10-26"), .int(88), .int(131), .int(38)])
        var gap = try #require(DataDemo.weekly)
        gap.rows.remove(at: 1)
        #expect(DataFormat.table(gap).rows.first == [.string("2026-10-26"), .int(88), .int(38), .null])
    }

    @Test func aPictureOverTimeLeavesNoWeekOutAndDrawsCutShortOnesApart() throws {
        var answer = try #require(DataDemo.weekly)
        answer.rows.removeAll { $0[0] == .string("2026-11-09") }
        let series = try #require(DataSeries(answer, DataDemo.clock))
        #expect(series.lines.map(\.id) == ["ios", "android", "web"] && series.days.count == 8)
        #expect(series.lines[0].values[2] == 0 && series.partial == [7] && series.latest == 6)
        #expect(series.change(series.lines[0], at: 7) == nil && series.change(series.lines[0], at: 6)! > 19)
        #expect(series.ticks.count <= 7 && series.ticks.last == 7)
        answer.rows = (1...9).map { [.string("2026-12-07"), .string("g\($0)"), .int(Int64($0))] }
        let many = try #require(DataSeries(answer, DataDemo.clock))
        #expect(many.lines.first?.id == "g9" && many.lines.count == 6 && many.hidden == 3)
    }

    @Test func everyAnswerGetsThePictureThatFitsIt() throws {
        #expect(DataForm.fitting(try #require(DataDemo.weekly)) == [.line, .columns, .table])
        #expect(DataForm.fitting(DataDemo.overview[2]) == [.bars, .table])
        #expect(DataForm.fitting(try #require(Self.funnel)) == [.steps, .table])
        #expect(DataForm.fitting(try #require(Self.compared)) == [])
    }

    @Test func theTakeawayIsTrueToTheRows() throws {
        #expect(DataDemo.weekly?.takeaway(DataDemo.clock) == "ios leads every week, with 50% of the total.")
        #expect(DataDemo.overview[0].takeaway(DataDemo.clock) == "The latest full week is the highest shown: 283.")
        #expect(DataDemo.overview[2].takeaway(DataDemo.clock) == "IN is 36% of the total.")
        #expect(Self.funnel?.takeaway(DataDemo.clock) == "The biggest drop is before “Tried to pay”: 1,011 of 1,139 stop there.")
        #expect(Self.compared?.takeaway(DataDemo.clock) == "36 more than Nov 1 – Nov 19.")
        var people = try #require(DataDemo.weekly)
        people.plan.measures[0].count = .people
        #expect(people.takeaway(DataDemo.clock) == "ios is highest every week.")   // one person can be on two platforms
        // Two measures are not parts of a whole.
        let two = DataDemo.answer(#"{"kind": "numbers", "title": "t", "per": "week", "measures": [{"name": "Sign-ups", "source": "users", "count": "rows"}, {"name": "Paid", "source": "payments", "count": "rows"}]}"#,
                                  [[.string("2026-11-30"), .int(70), .int(30)], [.string("2026-12-07"), .int(80), .int(20)]])
        #expect(two != nil && two?.takeaway(DataDemo.clock) == nil)
    }

    /// What did not fit is unknown, not zero.
    @Test func aCutAnswerStopsBeforeTheCut() throws {
        var answer = try #require(DataDemo.weekly)
        answer.rows.removeAll { ($0[0].string ?? "") > "2026-11-23" }
        answer.isCut = true
        let series = try #require(DataSeries(answer, DataDemo.clock))
        #expect(series.days.last?.text == "2026-11-16" && series.lines.allSatisfy { $0.values.last != 0 })
        #expect(!answer.adds)
    }

    @Test func anotherYearIsSaid() throws {
        #expect(DataFormat.period(DataPeriod(from: "2025-11-01", to: "2025-11-30"), DataDemo.clock).contains("2025"))
        #expect(!DataFormat.period(DataPeriod(from: "2026-11-02", to: "2026-11-20"), DataDemo.clock).contains("2026"))
    }

    @Test func aContainersOwnSettingsMakeItsAddress() throws {
        let made = try DataAddress(try #require(DataNearby.address(["PATH=/bin", "POSTGRES_USER=app", "POSTGRES_PASSWORD=p@ss/w#rd=1", "POSTGRES_DB=shop"], port: 5544)))
        #expect(made.user == "app" && made.password == "p@ss/w#rd=1" && made.database == "shop" && made.port == 5544 && made.host == "127.0.0.1" && made.encryption == .off)
        let plain = try DataAddress(try #require(DataNearby.address(["POSTGRES_PASSWORD=x"], port: 1)))
        #expect(plain.user == "postgres" && plain.database == "postgres")
        func other(_ kind: DataKind, _ settings: String...) throws -> String { try "\(#require(DataNearby.address(settings, kind, port: 5)))" }
        #expect(try other(.mysql, "MYSQL_ROOT_PASSWORD=r", "MYSQL_DATABASE=shop", "MYSQL_USER=app", "MYSQL_PASSWORD=x") == "mysql://app:x@127.0.0.1:5/shop")
        #expect(try other(.mysql, "MARIADB_ROOT_PASSWORD=r", "MARIADB_DATABASE=shop") == "mysql://root:r@127.0.0.1:5/shop")
        #expect(try other(.sqlserver, "ACCEPT_EULA=Y", "MSSQL_SA_PASSWORD=x") == "sqlserver://sa:x@127.0.0.1:5" && other(.sqlserver, "SA_PASSWORD=y") == "sqlserver://sa:y@127.0.0.1:5")
        #expect(try other(.clickhouse, "CLICKHOUSE_PASSWORD=x") == "clickhouse://default:x@127.0.0.1:5/default")
        #expect(try other(.mongodb, "MONGO_INITDB_ROOT_USERNAME=root", "MONGO_INITDB_ROOT_PASSWORD=x") == "mongodb://root:x@127.0.0.1:5/?authSource=admin" && other(.mongodb) == "mongodb://127.0.0.1:5/")
        #expect(try other(.elasticsearch, "ELASTIC_PASSWORD=x") == "elasticsearch://elastic:x@127.0.0.1:5?sslmode=require" && other(.elasticsearch, "xpack.security.enabled=false", "ELASTIC_PASSWORD=x") == "elasticsearch://127.0.0.1:5")
        func redis(_ environment: [String], _ command: [String]) -> String? { DataNearby.address(environment, .redis, port: 5, command: command) }
        #expect(redis([], ["docker-entrypoint.sh", "redis-server"]) == "redis://127.0.0.1:5" && redis([], ["redis-server", "--requirepass", "x"]) == "redis://:x@127.0.0.1:5" && redis(["REDIS_PASSWORD=y"], []) == "redis://:y@127.0.0.1:5")
        #expect(redis(["REDIS_PASSWORD_FILE=/run/secret"], []) == nil && redis([], ["sh", "-c", "redis-server --requirepass $PASS"]) == nil)
        #expect(try other(.s3, "MINIO_ROOT_USER=app", "MINIO_ROOT_PASSWORD=practice1") == "s3://app:practice1@127.0.0.1:5" && other(.rabbitmq) == "rabbitmq://guest:guest@127.0.0.1:5")
        // Port 9000 without MinIO's settings is something else, such as PHP.
        #expect(DataNearby.address([], .s3, port: 5, command: ["php-fpm"]) == nil && DataNearby.address([], .s3, port: 5, command: ["/usr/bin/docker-entrypoint.sh", "minio", "server"]) != nil)
        #expect(DataNearby.address(["MONGO_INITDB_ROOT_USERNAME=root"], .mongodb, port: 1) == nil && DataNearby.address([], .elasticsearch, port: 1) == nil)
        #expect(DataNearby.address(["MYSQL_RANDOM_ROOT_PASSWORD=1", "MYSQL_DATABASE=shop"], .mysql, port: 1) == nil)
        #expect(try other(.mysql, "MYSQL_ROOT_PASSWORD=r") == "mysql://root:r@127.0.0.1:5/" && DataNearby.address([], .mysql, port: 1) == nil)
        #expect(DataNearby.address([], .clickhouse, port: 1) == nil)
    }

    /// A server with several databases asks which one; the only one there is opens by itself.
    @Test(arguments: [["shop", "blog"], ["shop"]]) func aServerWithoutANamedDatabaseOffersItsOwn(_ names: [String]) async throws {
        let secrets = ToolServerSecrets.memory(), found = DataNearby(id: "a", name: "shop-db", image: "mariadb:11", address: "mysql://root:p%40s@127.0.0.1:5/")
        let store = DataStore(secrets: secrets, outside: .init(connect: { address in
            if address.database.isEmpty { throw DataPlaces(asked: "", names: names) }
            return (await DataDemo.schema, false, { _, _ in [[.int(1)]] })
        }, model: DataModel { _, _ in "" }, nearby: { [found] }), clock: { DataDemo.clock })
        store.connect(found)
        await store.settle()
        #expect(store.problem == nil && store.opening == nil)
        if names.count > 1 {
            #expect(store.choice?.id == "a" && store.choice?.names == names && store.address == nil)
            store.connect(found, database: "shop")
            await store.settle()
        }
        #expect(store.choice == nil && store.schema != nil && store.address?.text == "mysql://root:p%40s@127.0.0.1:5/shop" && store.address?.password == "p@s")
    }

    /// One click, and no key until there is a question for Claude.
    @Test func aFoundDatabaseConnectsWithoutAKey() async throws {
        let log = Log(), found = DataNearby(id: "a", name: "shop-db", image: "postgres:17", address: Self.text)
        let store = DataStore(secrets: .memory(), outside: .init(connect: { _ in (await DataDemo.schema, false, { sql, _ in await log.rows(sql) }) },
                                                                 model: DataModel { _, messages in await log.asked(messages); return Self.signups }, nearby: { [found] },
                                                                 sample: { tell in await tell("Making up people"); return ("abc", "postgres://\(DataSample.reader):x@127.0.0.1:1/sample") }), clock: { DataDemo.clock })
        await store.findNearby()
        store.connect(try #require(store.nearby.first))
        await store.settle()
        #expect(store.schema != nil && store.opening == nil && !store.hasKey && !store.overview.isEmpty && !store.isSample)
        store.question = "signups"; store.ask(); await store.settle()
        #expect(store.asksForKey && store.answer == nil && store.problem == nil)
        #expect(await log.questions.isEmpty)
        store.disconnect()
        store.trySample()
        await store.settle()
        #expect(store.isSample && store.schema != nil && store.progress == nil)
        #expect(store.containerID == "abc")
    }

    /// A sample that finishes late must not take the place of an address someone typed, nor come back after Disconnect.
    @Test func aLateSampleNeverReplacesAChosenDatabase() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let secrets = ToolServerSecrets.memory()
        let store = DataStore(secrets: secrets, outside: .init(connect: { _ in (await DataDemo.schema, false, { _, _ in [[.int(1)]] }) }, model: DataModel { _, _ in "" },
                                                               sample: { _ in for await _ in gate { break }; return ("abc", "postgres://\(DataSample.reader):x@127.0.0.1:1/sample") }), clock: { DataDemo.clock })
        store.trySample()
        try await store.connect(Self.text, key: "")
        open.yield(); open.finish()
        await store.settle()
        #expect(store.address?.text == Self.text && !store.isSample && store.opening == nil && store.work == nil)
        store.disconnect()
        store.trySample(); store.disconnect()
        await store.settle()
        #expect(store.address == nil && store.schema == nil && store.opening == nil)
    }

    /// Cancel that lands while the database is answering.
    @Test func cancelWhileConnectingSavesNothing() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self), (reached, arrive) = AsyncStream.makeStream(of: Void.self)
        let found = DataNearby(id: "a", name: "shop-db", image: "postgres:17", address: Self.text)
        let store = DataStore(secrets: .memory(), outside: .init(connect: { _ in
            arrive.yield()
            await Task.detached { for await _ in gate { break } }.value
            return (await DataDemo.schema, false, { _, _ in [[.int(1)]] })
        }, model: DataModel { _, _ in "" }), clock: { DataDemo.clock })
        store.connect(found)
        for await _ in reached { break }
        store.stopOpening()
        open.yield(); open.finish()
        await store.settle()
        #expect(store.address == nil && store.schema == nil && store.work == nil && store.problem == nil)
    }

    @Test func onlyTheSamplesOwnContainerIsFilled() {
        func container(_ name: String, _ labels: [String: String]) -> ContainerSummary {
            ContainerSummary(id: name, names: ["/" + name], image: "x", state: "running", status: "Up", created: 0, labels: labels)
        }
        #expect(DataSample.isOurs(container(DataSample.name, [DataSample.label: ""])))
        #expect(!DataSample.isOurs(container("mine", [DataSample.label: ""])) && !DataSample.isOurs(container(DataSample.name, [:])))
        #expect(DataSample.password(["POSTGRES_PASSWORD=x@evil.example:5432/db?a="]) == nil)
        let made = (DataSample.createBody(port: 1)["Env"] as? [String]) ?? []
        #expect(DataSample.password(made) != nil)
        #expect(DataNearby.address(["POSTGRES_PASSWORD_FILE=/run/secrets/db"], port: 1) == nil)
        #expect(DataNearby.isHere("0.0.0.0") && DataNearby.isHere(nil) && !DataNearby.isHere("192.168.1.5"))
    }

    /// The real container, on the engine that is running here. Off unless given the engine's socket. It is left running for a second look.
    @Test func theAdviceForASaferLoginFitsTheServer() throws {
        func advice(_ address: String, _ canWrite: Bool? = true) throws -> DataDetailsSheet.SaferLogin? { DataDetailsSheet.saferLogin(try DataAddress(address), canWrite: canWrite) }
        #expect(try advice("postgres://a:b@localhost/shop", false) == nil && advice("postgres://a:b@localhost/shop")?.text?.contains("pg_read_all_data") == true)
        // Atlas makes logins on its website, and a server without a login has none to make safer.
        #expect(try advice("mongodb+srv://a:b@shop.abc.mongodb.net/shop")?.text == nil && advice("mongodb://localhost/shop")?.text == nil && advice("elasticsearch://localhost")?.text == nil)
        #expect(try advice("mongodb://a:b@localhost/shop?authSource=admin")?.text?.contains("getSiblingDB('admin')") == true)
        #expect(try advice("elasticsearch://a:b@localhost")?.text?.contains("/_security/role") == true && advice("elasticsearch://a:b@localhost", nil)?.text?.contains("/_plugins/_security") == true)
        #expect(try advice("sqlserver://sa:b@localhost/my%5Dshop")?.text?.contains("USE [my]]shop];") == true && advice("sqlserver://sa:b@localhost/shop", false) == nil)
        #expect(try advice("dynamodb://a:b@eu-west-1", nil)?.text?.contains("dynamodb:Scan") == true)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_DATA_SAMPLE"] != nil)) func liveSample() async throws {
        let api = DockerAPI(path: ProcessInfo.processInfo.environment["NOODLE_DATA_SAMPLE"] ?? "")
        let store = DataStore(secrets: .memory(), outside: .init(connect: DataStore.Outside.live.connect, model: DataModel { _, _ in "" },
                                                                 nearby: { await DataNearby.find(api) }, sample: { try await DataSample(api: api).start($0) }))
        for _ in 1...2 {   // made, then filled again
            let began = ContinuousClock.now
            store.trySample()
            await store.settle()
            print("LIVE sample: \(ContinuousClock.now - began), \(store.problem ?? "fine"), \(store.schema?.tables.map { "\($0.name) \($0.rows)" } ?? [])")
            #expect(store.isSample && store.canWrite == false && store.overview.count == 3 && store.problem == nil)
            store.disconnect()
        }
        await store.findNearby()
        print("LIVE nearby: \(store.nearby.map(\.name))")
        store.connect(try #require(store.nearby.first { $0.name == "ask-your-data-sample" }))
        await store.settle()
        #expect(store.schema != nil && store.problem == nil)
    }

    @Test func aQuestionAskedAgainSkipsClaude() async throws {
        let log = Log(), store = store(log)
        try await store.connect(Self.text, key: Self.key)
        for text in ["How many signups?", "how many signups? "] { store.question = text; store.ask(); await store.settle() }
        #expect(await log.questions.count == 1 && store.answer != nil && store.work == nil && store.chosen == nil)
    }

    @Test func twoQuickChangesBothCount() async throws {
        let store = store(Log())
        try await store.connect(Self.text, key: Self.key)
        store.question = "signups"; store.ask(); await store.settle()
        store.change { $0.by = [.field("users.country")] }
        store.change { $0.setPeriod(nil) }
        await store.settle()
        #expect(store.answer?.rows == [[.string("IN"), .int(42)]])
        #expect(store.answer?.plan.by == [.field("users.country")] && store.answer?.plan.period == nil && store.answer?.plan.title == "Sign-ups by country")
    }

    @Test func aReadStillRunningCannotBringADatabaseBack() async throws {
        let gate = AsyncStream<Void>.makeStream(), secrets = ToolServerSecrets.memory(), first = Counter()
        let store = DataStore(secrets: secrets, outside: .init(connect: { _ in
            if await first.next() > 1 { for await _ in gate.stream { break } }
            return (await DataDemo.schema, false, { _, _ in [[.int(1)]] })
        }, model: DataModel { _, _ in Self.signups }), clock: { DataDemo.clock })
        try await store.connect(Self.text, key: Self.key)
        let reading = Task { await store.readAgain() }
        while store.work != .connecting { await Task.yield() }
        store.disconnect()
        gate.continuation.yield()
        await reading.value
        #expect(store.address == nil && store.schema == nil && store.problem == nil)
    }
    private actor Counter { var count = 0; func next() -> Int { count += 1; return count } }

    static let cameBack = DataDemo.answer(#"{"kind": "retention", "title": "People who come back after a month", "start": {"source": "users"}, "back": {"name": "Paid", "source": "payments"}, "from_day": 30, "to_day": 37}"#,
                                          [[.int(5120), .int(1536), .double(30)]])
    static let funnel = DataDemo.answer(#"{"kind": "funnel", "title": "From sign-up to paid", "steps": [{"name": "Signed up", "source": "users"}, {"name": "Tried to pay", "source": "payments"}, {"name": "Paid", "source": "payments", "where": [{"field": "payments.status", "op": "is", "values": ["succeeded"]}]}]}"#,
                                        [[.int(1139), .int(128), .int(116), .double(10.18)]])
    static let compared = DataDemo.answer(#"{"kind": "numbers", "title": "Sign-ups this month", "measures": [{"name": "Sign-ups", "source": "users", "count": "rows"}], "period": {"from": "2026-12-01", "to": "2026-12-19"}, "compare_with": {"from": "2026-11-01", "to": "2026-11-19"}}"#,
                                          [[.int(768), .int(732), .double(4.918)]])
}

extension RenderTests {
    @MainActor @Suite struct DataRenderTests {
        private func shot(_ name: String, _ size: CGSize, _ view: some View, dark: Bool = false, controls: Bool = true) async {
            let r = await RenderHarness.render(view.environment(\.productTone, Route.data.tone).environment(\.dataArrivesAtOnce, true).buttonStyle(.neutralAction).frame(width: size.width, height: size.height),
                                               name: name, size: size, dark: dark, compositeAppKitControls: controls)
            #expect(r.inkRatio > 0.01, "\(name) rendered blank: \(r.png.path)")
        }

        @Test func pagesRender() async throws {
            let page = CGSize(width: 900, height: 760)
            await shot("data-answer", page, DataPage(store: DataDemo.store))
            await shot("data-answer-dark", page, DataPage(store: DataDemo.store), dark: true)
            await shot("data-overview", CGSize(width: 900, height: 560), DataPage(store: DataDemo.make(nil)))
            await shot("data-overview-narrow", CGSize(width: 440, height: 900), DataPage(store: DataDemo.make(nil)))
            await shot("data-ranking", CGSize(width: 900, height: 560), DataPage(store: DataDemo.make(DataDemo.overview[2])))
            await shot("data-funnel", CGSize(width: 900, height: 560), DataPage(store: DataDemo.make(DataTests.funnel, asked: "sign-up to paid")))
            #expect(DataTests.cameBack != nil)
            let near = DataStore(secrets: .memory(), outside: .init(connect: { _ in throw CancellationError() }, model: DataModel { _, _ in "" },
                                                                    nearby: { [DataNearby(id: "a", name: "shop-db", image: "postgres:17-alpine", address: ""), DataNearby(id: "b", name: "habits-postgres-1", image: "pgvector/pgvector:pg17", address: "")] }))
            await near.findNearby()
            await shot("data-nearby", CGSize(width: 900, height: 760), DataPage(store: near))
            let several = DataStore(secrets: .memory(), outside: .init(connect: { _ in throw DataPlaces(asked: "", names: ["shop", "blog", "analytics"]) }, model: DataModel { _, _ in "" },
                                                                       nearby: { [DataNearby(id: "a", name: "shop-db", image: "mariadb:11", address: "mysql://root@127.0.0.1:1/"), DataNearby(id: "b", name: "habits-postgres-1", image: "pgvector/pgvector:pg17", address: "")] }))
            await several.findNearby()
            several.connect(several.nearby[0])
            await several.settle()
            await shot("data-which-database", CGSize(width: 900, height: 760), DataPage(store: several))
            await shot("data-comeback", CGSize(width: 900, height: 420), DataPage(store: DataDemo.make(DataTests.cameBack, asked: "who comes back")))
            await shot("data-counting", CGSize(width: 900, height: 400), DataPage(store: DataDemo.make(nil, asked: "new users by week", chosen: DataDemo.weekly?.plan)))
            await shot("data-welcome", CGSize(width: 900, height: 860), DataPage(store: DataStore(secrets: .memory(), clock: { DataDemo.clock }, demo: true)))
            // SwiftUI already drew the secure fields. A second AppKit pass covers them with black rectangles.
            await shot("data-connect", CGSize(width: 520, height: 470), DataConnectSheet(store: DataStore(secrets: .memory())), controls: false)
            let wide = CGSize(width: 1000, height: 640)
            await shot("databases-row", wide, DataWorkspacePage(store: DataDemo.workspace(.row)), controls: false)
            await shot("databases-row", wide, DataWorkspacePage(store: DataDemo.workspace(.row)), dark: true, controls: false)
            let env = await Fixture.loaded()
            env.nav.open(.route(.tables))
            await shot("databases-window", CGSize(width: 1240, height: 640), HStack(spacing: 0) { SidebarView(env: env) {}.frame(width: 220); DataWorkspacePage(store: DataDemo.connections.current) }, controls: false)
            await shot("databases-chat", wide, DataWorkspacePage(store: DataDemo.workspace(.chat)), controls: false)
            await shot("databases-query", wide, DataWorkspacePage(store: DataDemo.workspace(.query)), controls: false)
            await shot("data-details", CGSize(width: 520, height: 560), DataDetailsSheet(store: DataDemo.store))
        }

        @Test func chatKeepsTheAnswerAndItsStepsTogether() async {
            let answered = DataDemo.workspace(.chat)
            ViewText(DataChatView(store: answered), "Completed chat").expect(
                shows: ["How many people sign up each week?", "Plan", "Read", "Open as Query", "Preview what’s sent"])
            await shot("chat-compact-dark", CGSize(width: DataPane.sideWidth, height: 540), DataChatView(store: answered), dark: true, controls: false)

            let empty = DataDemo.workspace(.row)
            empty.workspace.side = .chat
            ViewText(DataChatView(store: empty), "New chat").expect(
                shows: ["Try asking", "Example chat. Nothing is sent."], hides: ["Open as Query"])
            await shot("chat-narrow", CGSize(width: 640, height: 520), DataWorkspacePage(store: empty), controls: false)
        }

        /// What Claude sees is said before anything connects.
        @Test func thePrivacyNoteComesFirst() {
            ViewText(DataConnectSheet(store: DataStore(secrets: .memory())), "connect")
                .expect(shows: ["Claude sees", "table and column names", "Claude never sees", "your rows or the results", "Connect",
                                "SQLite file path", "Keychain so you can reconnect", "Anthropic API key (optional)", "for Claude and Tasks", "Anthropic charges"])
            ViewText(DataKeySheet(store: DataStore(secrets: .memory())), "Ask Claude")
                .expect(shows: ["Claude needs an Anthropic API key", "Save and Ask"], hides: ["Anthropic API key (optional)"])
            ViewText(DataPage(store: DataStore(secrets: .memory())), "Before trying the sample")
                .expect(shows: ["Try Sample Data", "Keychain", "sample connections"])
        }

        /// The whole way with a real database and the real model: connect, ask, click. Off unless an address is given. Without a key it asks through the `claude` command. Pictures land in `render/data-live-*`.
        @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_DATA_PAGE_URL"] != nil)) func liveQuestionsRender() async throws {
            let given = ProcessInfo.processInfo.environment, key = given["NOODLE_DATA_PAGE_KEY"]
            let store = DataStore(secrets: .memory(), outside: .init(connect: DataStore.Outside.live.connect, model: DataModel { system, messages in
                if let path = given["NOODLE_DATA_PAGE_PROMPT"] { try Data(system.utf8).write(to: URL(fileURLWithPath: path)) }
                return try await key == nil ? claudeCommand(system, messages) : DataModel.claude { key }.reply(system, messages)
            }))
            try await store.connect(given["NOODLE_DATA_PAGE_URL"] ?? "", key: key ?? "sk-ant-made-up-0000000000000000")
            await store.settle()
            #expect(store.overview.count == 3)
            await shot("data-live-start", CGSize(width: 900, height: 600), DataPage(store: store))
            for (i, question) in ["are signups better than last month?", "weekly active users on each platform, last 8 weeks", "which countries bring in the most revenue?", "how do users go from signup to paid?"].enumerated() {
                store.question = question
                var began = ContinuousClock.now
                store.ask()
                await store.settle()
                print("LIVE \(question): \(ContinuousClock.now - began), \(store.problem ?? store.unanswered ?? store.answer?.plan.title ?? "nothing")")
                #expect(store.answer != nil && store.problem == nil, "\(question)")
                await shot("data-live-\(i + 1)", CGSize(width: 900, height: 760), DataPage(store: store))
                began = .now
                store.ask()
                await store.settle()
                print("LIVE again: \(ContinuousClock.now - began)")
                began = .now
                store.change { $0.setPeriod(DataPeriodChoice.last90.period(store.clock())) }
                await store.settle()
                print("LIVE click: \(ContinuousClock.now - began)")
                #expect(store.problem == nil)
            }
        }
    }
}

/// Claude as the signed-in command answers: no tools, no settings, nothing kept.
private func claudeCommand(_ system: String, _ messages: [DataMessage]) async throws -> String {
    try await withCheckedThrowingContinuation { done in
        DispatchQueue.global().async {
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["claude", "-p", "--model", "sonnet", "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence",
                                 "--system-prompt", system, "--output-format", "json"]
            process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") || $0.key == "CLAUDE_CONFIG_DIR" }
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
            do {
                try process.run()
                try input.fileHandleForWriting.write(contentsOf: Data(messages.map(\.text).joined(separator: "\n\n").utf8))
                try input.fileHandleForWriting.close()
                let value = try JSONDecoder().decode(JSONValue.self, from: output.fileHandleForReading.readDataToEndOfFile())
                done.resume(returning: value["result"]?.string ?? "")
            } catch { done.resume(throwing: error) }
        }
    }
}
