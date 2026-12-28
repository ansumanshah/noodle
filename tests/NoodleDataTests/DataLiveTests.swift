import Foundation
import NoodleCore
import Testing
@testable import NoodleData

private let live = ProcessInfo.processInfo.environment

/// Against the made-up database of `bench/ask-your-data`. Off unless `NOODLE_DATA_URL` names it.
@Suite(.serialized, .enabled(if: live["NOODLE_DATA_URL"] != nil)) struct DataLiveTests {
    private func reader() throws -> PostgresReader { PostgresReader(try DataAddress(live["NOODLE_DATA_URL"] ?? "")) }

    @Test func theTablesAreReadWithoutAnyonesDetails() async throws {
        let reader = try reader(), schema = try await reader.schema()
        #expect(schema.people == "users" && schema.tables.map(\.name) == ["events", "habits", "payments", "subscriptions", "users"])
        #expect(schema.column("users.country")?.values?.count == 6)
        #expect(schema.column("users.email")?.values == nil && !schema.description.contains("example.test"))
        await reader.close()
    }

    /// The same choices give the same numbers as the prototype that was measured.
    @Test(.enabled(if: live["NOODLE_DATA_ANSWERS"] != nil)) func answersMatchThePrototype() async throws {
        let reader = try reader(), schema = try await reader.schema()
        let ask = AskData(schema: schema, clock: Shop.clock, model: DataModel { _, _ in "" }, reader: reader)
        var compared = 0
        for path in (live["NOODLE_DATA_ANSWERS"] ?? "").split(separator: ",") {
            guard case .array(let answers) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: String(path)))) else { continue }
            for answer in answers {
                guard let reply = answer["reply"], case .array(let wanted) = answer["rows"] else { continue }
                let id = answer["id"]?.int ?? 0
                guard case .plan(let plan) = try DataReply(text: String(decoding: JSONEncoder().encode(reply), as: UTF8.self)) else { continue }
                let got = try await ask.run(plan)
                #expect(got.rows.count == wanted.count, "question \(id)")
                for case (let row, .array(let want)) in zip(got.rows, wanted) {
                    // A funnel lost its share of each step, which the page works out itself.
                    let want = plan.kind == .funnel ? Array(want.prefix(plan.by.count + plan.steps.count)) + want.suffix(1) : want
                    #expect(row.count == want.count && zip(row, want).allSatisfy { a, b in a == b || a.double.flatMap { x in b.double.map { abs(x - $0) < 1e-6 } } ?? false }, "question \(id): \(row) \(want)")
                }
                compared += 1
            }
        }
        #expect(compared > 0)
        await reader.close()
    }

    @Test(arguments: ["delete from users returning id as c0", "with gone as (delete from users returning id) select id as c0 from gone", "select 1 as c0) x; delete from users; --",
                      "select setval('payments_id_seq', 1) as c0", "select lo_create(0) as c0"]) func nothingCanBeWritten(_ sql: String) async throws {
        let reader = try reader()
        await #expect(throws: DataRefusal.self) { try await reader.rows(sql) }
        #expect(try await reader.rows("select count(*) c0 from users").first?.first == .int(6000))
        await reader.close()
    }

    @Test func aSlowQuestionStopsAndTheNextOneWorks() async throws {
        let reader = try reader()
        await #expect(throws: DataRefusal.self) { try await reader.rows("select pg_sleep(5)::text c0", seconds: 1) }
        #expect(try await reader.rows("select 1 c0") == [[.int(1)]])
        #expect(try await reader.canWrite() == (live["NOODLE_DATA_READONLY"] == nil))
        await reader.close()
    }

    /// Stop ends the question on the server too, and the next one is not held up by it.
    @Test func stoppingReachesTheServer() async throws {
        let reader = try reader(), watcher = try self.reader()
        let running = "select count(*) c0 from pg_stat_activity where state = 'active' and query like '%pg_sleep(17)%' and pid <> pg_backend_pid()"
        let slow = Task { try await reader.rows("select pg_sleep(17)::text c0") }
        while try await watcher.rows(running).first?.first != .int(1) { try await Task.sleep(for: .milliseconds(50)) }
        let began = ContinuousClock.now
        slow.cancel()
        await #expect(throws: CancellationError.self) { try await slow.value }
        #expect(try await reader.rows("select 2 c0") == [[.int(2)]])
        #expect(try await watcher.rows(running).first?.first == .int(0))
        #expect(ContinuousClock.now - began < .seconds(5))
        await reader.close()
        await watcher.close()
    }

    @Test func lettingGoClosesTheConnection() async throws {
        let watcher = try reader()
        guard case .int(let pid)? = try await self.reader().rows("select pg_backend_pid() c0").first?.first else { Issue.record("no process"); return }
        let open = "select count(*) c0 from pg_stat_activity where pid = \(pid)"
        for _ in 0..<100 { if try await watcher.rows(open).first?.first == .int(0) { break }; try await Task.sleep(for: .milliseconds(20)) }
        #expect(try await watcher.rows(open).first?.first == .int(0))
        await watcher.close()
    }

    /// A SELECT can call a function that writes. The server refuses that as well.
    @Test(.enabled(if: live["NOODLE_DATA_WRITER"] != nil)) func aFunctionCannotWriteEither() async throws {
        let reader = try reader()
        await #expect(throws: DataRefusal("The database answered: cannot execute INSERT in a read-only transaction")) { try await reader.rows("select \(live["NOODLE_DATA_WRITER"] ?? "")() c0") }
        await reader.close()
    }

    @Test func wrongPasswordsDatabasesAndPortsAreSaidPlainly() async throws {
        let text = live["NOODLE_DATA_URL"] ?? ""
        let missing = PostgresReader(try DataAddress(text.replacingOccurrences(of: "/plume", with: "/nowhere")))
        await #expect(throws: DataRefusal("There is no database named nowhere on 127.0.0.1.")) { try await missing.schema() }
        let closed = PostgresReader(try DataAddress("postgres://app@127.0.0.1:1/plume"))
        await #expect(throws: DataRefusal("Could not connect to 127.0.0.1 on port 1. Check the address and that the database is running.")) { try await closed.schema() }
    }

    /// Answers a file of questions with the real model and writes them for `ask.py score`.
    @Test(.enabled(if: live["NOODLE_DATA_EXAM"] != nil)) func exam() async throws {
        let reader = try reader(), schema = try await reader.schema()
        let ask = AskData(schema: schema, clock: Shop.clock, model: .claudeCommand, reader: reader)
        guard case .array(let questions) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: live["NOODLE_DATA_EXAM"] ?? ""))) else { return }
        let only = live["NOODLE_DATA_ONLY"]?.split(separator: ",").compactMap { Int64($0) }
        let asked = questions.filter { question in only.map { $0.contains(question["id"]?.int ?? 0) } ?? true }
        var answers: [JSONValue] = []
        for batch in stride(from: 0, to: asked.count, by: 5) {
            answers += try await withThrowingTaskGroup(of: JSONValue.self) { group in
                for question in asked[batch..<min(batch + 5, asked.count)] { group.addTask { try await Self.answer(question, ask) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
        }
        answers.sort { ($0["id"]?.int ?? 0) < ($1["id"]?.int ?? 0) }
        try JSONEncoder().encode(answers).write(to: URL(fileURLWithPath: live["NOODLE_DATA_OUT"] ?? "/dev/null"))
        await reader.close()
    }

    private static func answer(_ question: JSONValue, _ ask: AskData) async throws -> JSONValue {
        let began = Date()
        var out: [String: JSONValue] = ["id": question["id"] ?? .null, "question": question["question"] ?? .null, "tries": .int(1), "query_ms": .int(0)]
        do {
            switch try await ask.ask(question["question"]?.string ?? "") {
            case .cannotAnswer(let why): out["refused"] = .string(why)
            case .answer(let answer):
                out["columns"] = .array(answer.query.columns.map { .string($0.title) })
                out["rows"] = .array(answer.rows.map(JSONValue.array))
                out["notes"] = .array(answer.notes.map(JSONValue.string))
                out["title"] = .string(answer.plan.title)
                out["plan"] = .string(String(describing: answer.plan))
            }
        } catch { out["error"] = .string(error.localizedDescription) }
        out["seconds"] = .double(Date().timeIntervalSince(began))
        return .object(out)
    }
}

extension DataModel {
    /// The Claude command as the accuracy test used it: no tools, no settings, nothing kept.
    fileprivate static let claudeCommand = DataModel { system, messages in
        let talk = messages.map { $0.role == .user ? $0.text : "Your last reply: \($0.text)" }.joined(separator: "\n\n")
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async {
                let process = Process(), input = Pipe(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = ["claude", "-p", "--model", "sonnet", "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence",
                                     "--system-prompt", system, "--output-format", "json"]
                process.environment = live.filter { !$0.key.hasPrefix("CLAUDE") || $0.key == "CLAUDE_CONFIG_DIR" }
                process.currentDirectoryURL = URL(fileURLWithPath: "/")
                (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
                do {
                    try process.run()
                    try input.fileHandleForWriting.write(contentsOf: Data(talk.utf8))
                    try input.fileHandleForWriting.close()
                    let value = try JSONDecoder().decode(JSONValue.self, from: output.fileHandleForReading.readDataToEndOfFile())
                    done.resume(returning: value["result"]?.string ?? "")
                } catch { done.resume(throwing: error) }
            }
        }
    }
}

/// Against the tables of `bench/ask-your-data/hard-shapes.sql`. Off unless `NOODLE_DATA_HARD_URL` names them.
@Suite(.enabled(if: live["NOODLE_DATA_HARD_URL"] != nil)) struct DataHardShapesTests {
    @Test func theyAreReadWithoutGuessing() async throws {
        let reader = try DataAddress(live["NOODLE_DATA_HARD_URL"] ?? "").reader(), schema = try await reader.schema(), sees = schema.description
        #expect(!["Asha", "Priya", "Tom Reed", "made-up-key", "98200"].contains { sees.contains($0) }, "\(sees)")
        #expect(schema.column("orders.stage")?.values == ["closed", "open"])
        #expect(schema.column("orders.currency")?.valuesAreComplete == false)
        #expect(schema.table("orders")?.parents.map(\.column) == ["customer_id"])
        #expect(schema.table("tenants_users")?.keyRepeats == true && schema.table("users")?.keyRepeats == false)
        #expect(schema.table("tenants_user_visits")?.parents.isEmpty == true)
        let ask = AskData(schema: schema, clock: .now(), model: DataModel { _, _ in "" }, reader: reader)
        let answer = try await ask.run(Shop.plan(#"{"kind": "numbers", "title": "t", "measures": [{"name": "Buyers", "source": "orders", "count": "people"}, {"name": "Revenue", "source": "orders", "count": "sum", "field": "orders.amount"}]}"#))
        #expect(answer.rows == [[.int(50), .int(2_370_000)]] && answer.notes.count == 4, "\(answer.rows) \(answer.notes)")
        await reader.close()
    }
}

/// Two companies that both have a user 1, and an order of 100 that points at it, as `bench/ask-your-data/repeated-ids.sh` makes them. Off unless `NOODLE_DATA_REPEATS_URL` names them.
@Suite(.enabled(if: live["NOODLE_DATA_REPEATS_URL"] != nil)) struct DataRepeatedIdsTests {
    @Test func anOrderIsNotCountedForBoth() async throws {
        let reader = try DataAddress(live["NOODLE_DATA_REPEATS_URL"] ?? "").reader(), schema = try await reader.schema()
        #expect(schema.table("users")?.keyRepeats == true && schema.table("shops")?.keyRepeats == false)
        #expect(schema.table("orders")?.parents.map(\.table) == ["shops"], "\(schema.table("orders")?.parents ?? [])")
        await reader.close()
    }
}
