import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleData

/// A company's rules hold for the app, a command and an agent, and every opening leaves a line.
@Suite struct DataOpeningTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "noodle-opening-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var record: DatabaseRecord { DatabaseRecord(folder: folder) }
    private func company(_ change: (inout CompanySettings) -> Void) -> CompanySettings { var made = CompanySettings(); change(&made); return made }

    @Test func aDatabaseTheCompanyDoesNotNameStaysClosedAndIsRecorded() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try CompanySettings.$testing.withValue(company { $0.allowedDatabases = ["db.example.com"] }) {
            _ = try DataAddress("postgres://me:hunter2@db.example.com/shop").open(by: .app, record: record)
            #expect(throws: CompanyRefusal.database("shop on 127.0.0.1")) { try DataAddress("postgres://me:hunter2@127.0.0.1/shop").open(by: .app, record: record) }
            #expect(throws: CompanyRefusal.self) { try DataAddress("mongodb://me:x@db.example.com,other.example.com/shop").open(by: .app, record: record) }
        }
        let lines = record.latest(5)
        #expect(lines.map(\.allowed) == [false, false, true] && lines.last?.host == "db.example.com" && lines.last?.database == "shop" && lines.last?.by == .app)
        #expect(!String(decoding: try Data(contentsOf: folder.appending(path: "opened.jsonl")), as: UTF8.self).contains("hunter2"))
    }

    @Test func allowingLocalFilesNeverAllowsAServerCalledFiles() throws {
        let host = try DataAddress("postgres://reader@files/shop")
        let onlyFiles = company { $0.allowedDatabases = ["files"] }
        CompanySettings.$testing.withValue(onlyFiles) {
            #expect(throws: CompanyRefusal.self) { try host.open(by: .app, record: DatabaseRecord(folder: nil)) }
            #expect(throws: CompanyRefusal.self) { try host.checkAllowed() }
            #expect(throws: CompanyRefusal.self) { try host.onward(by: .command, record: DatabaseRecord(folder: nil))("FILES.") }
        }
    }

    @Test func ipv6OnlyPortsNeverSupplyAnIPv4Login() {
        #expect(!DataNearby.isHere("::"))
    }

    @Test(arguments: ["postgres://reader@localhost:65536/shop", "redis://localhost:0", "mongodb://localhost:99999/shop"])
    func badPortsAreRefused(_ address: String) {
        #expect(throws: DataRefusal.self) { try DataAddress(address) }
    }

    @Test func aFileNeedsTheWordFiles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = FileManager.default.temporaryDirectory.appending(path: "noodle-\(UUID().uuidString).db")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let address = try DataAddress(file.path(percentEncoded: false))
        try CompanySettings.$testing.withValue(company { $0.allowedDatabases = ["127.0.0.1"] }) {
            #expect(throws: CompanyRefusal.self) { try address.open(by: .app, record: record) }
        }
        try CompanySettings.$testing.withValue(company { $0.allowedDatabases = ["files"] }) { _ = try address.open(by: .app, record: record) }
    }

    @Test func commandsAndAgentsCanBeTurnedOffWhileTheAppStillWorks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let address = try DataAddress("postgres://me@127.0.0.1:1/shop")
        try await CompanySettings.$testing.withValue(company { $0.areDatabaseCommandsOff = true }) {
            _ = try address.open(by: .app, record: record)
            #expect(throws: CompanyRefusal.databaseCommands) { try address.open(by: .agent, record: record) }
            #expect(await DatabaseAnswer.reply(DatabaseRequest(.list, containers: []), record: record).error == CompanyRefusal.databaseCommands.description)
        }
    }

    @Test func aRedirectRechecksWhetherCommandsAreStillAllowed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let address = try DataAddress("sqlserver://reader@one.example.com/shop")
        let command = address.onward(by: .command, record: record)
        let agent = address.onward(by: .agent, record: record)
        let app = address.onward(by: .app, record: record)
        let host = "two.example.com"
        try command(host)
        try CompanySettings.$testing.withValue(company { $0.areDatabaseCommandsOff = true }) {
            #expect(throws: CompanyRefusal.databaseCommands) { try command(host) }
            #expect(throws: CompanyRefusal.databaseCommands) { try agent(host) }
            try app(host)
        }
        let lines = record.latest(4)
        #expect(lines.map(\.allowed) == [true, false, false, true])
        #expect(lines.map(\.by) == [.app, .agent, .command, .command])
    }

    @Test func aRefusedRedirectDoesNotHideALaterOpening() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let onward = try DataAddress("sqlserver://reader@one.example.com/shop").onward(by: .app, record: record)
        let host = "two.example.com"
        CompanySettings.$testing.withValue(company { $0.allowedDatabases = ["one.example.com"] }) {
            #expect(throws: CompanyRefusal.database("shop on two.example.com")) { try onward(host) }
        }
        try onward(host)
        try onward(host)
        #expect(record.latest(3).map(\.allowed) == [true, false])
    }

    /// An address can lead to servers it does not name.
    @Test func aServerThatIsNotOnTheListIsRefusedAndRecordedOnTheWay() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let onward = try DataAddress("sqlserver://me:hunter2@one.example.com/shop").onward(by: .agent, record: record)
        try CompanySettings.$testing.withValue(company { $0.allowedDatabases = ["one.example.com", "*.inside.example.com"] }) {
            for _ in 0..<2 { try onward("one.example.com"); try onward("a.inside.example.com") }
            #expect(throws: CompanyRefusal.database("shop on prod.example.com")) { try onward("prod.example.com") }
            #expect(try MongoStore.allowed([.init(hostname: "prod.example.com", port: 1), .init(hostname: "b.inside.example.com", port: 2)], onward).map(\.port) == [2])
            #expect(throws: CompanyRefusal.self) { try MongoStore.allowed([.init(hostname: "prod.example.com", port: 1)], onward) }
        }
        let lines = record.latest(9)
        #expect(lines.last?.host == "a.inside.example.com" && lines.filter(\.allowed).count == 2 && lines.filter { !$0.allowed }.allSatisfy { $0.host == "prod.example.com" && $0.by == .agent })
    }

    /// The part of a password after a slash would be recorded as the database's name.
    @Test(arguments: ["clickhouse://default:/secretpw@ch.example.com/db", "clickhouse://default:12/34secret@ch.example.com/db", "elasticsearch://key:/secretpw@es.example.com"])
    func aPasswordWithASlashIsRefusedBeforeItIsRecorded(_ text: String) {
        let problem = #expect(throws: DataRefusal.self) { try DataAddress(text) }
        #expect(problem?.localizedDescription.contains("secret") == false)
    }

    @Test func aQuestionOpensNoOtherFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "noodle-\(UUID().uuidString).db").path(percentEncoded: false)
        try Data().write(to: URL(fileURLWithPath: file))
        defer { try? FileManager.default.removeItem(atPath: file) }
        let address = try DataAddress("redis://127.0.0.1")
        for reader in [SQLiteReader(memoryFor: address), SQLiteReader(try DataAddress(file))] {
            await #expect(throws: DataRefusal.self) { try await reader.rows("attach '\(file)' as other") }
            #expect(try await reader.rows("select 1").count == 1)
        }
    }

    @Test func anAgentIsRecordedAsOne() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        var request = DatabaseRequest(.tables, containers: [.init(name: "shop", image: "postgres", ports: [.init(inside: 5432, outside: 1, address: "127.0.0.1")], environment: ["POSTGRES_PASSWORD=hunter2"], command: [])])
        request.containers[0].id = String(repeating: "a", count: 64)
        request.socketPath = folder.appendingPathComponent("absent.sock").path
        (request.name, request.opener) = ("shop", .agent)
        _ = await DatabaseAnswer.reply(request, record: record)
        #expect(record.latest(5).map(\.by) == [.agent])
    }

    @Test func nothingGoesToClaudeWhenCloudAIIsOff() async {
        let model = DataModel.claude { Issue.record("the key was read"); return "x" }
        await CompanySettings.$testing.withValue(company { $0.isCloudAIOff = true }) {
            await #expect(throws: CompanyRefusal.cloudAI) { try await model.reply("", []) }
        }
    }
}
