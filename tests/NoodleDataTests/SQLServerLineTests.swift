import Foundation
import NoodleCore
import Synchronization
import Testing
@testable import NoodleData

/// The reader against a pretend server on this Mac. What a real one does is only proven by `DataEnginesTests` with an address.
@Suite struct SQLServerLineTests {
    private static let rows: @Sendable (String) -> [UInt8]? = { sql in
        if sql.contains("slow") { return nil }
        if sql.contains("missing") { return Made.error(208, "Invalid object name 'missing'.") + Made.done(2) }
        let count = sql.contains("many") ? 40 : 1
        return Made.columns([(Made.int, "n"), (Made.text, "word")]) + (0..<count).flatMap { [0xD1] + Made.int(Int32($0)) + Made.text(String(repeating: "é", count: 300)) } + Made.done()
    }
    private func reader(_ server: PretendSQLServer, _ host: String = "127.0.0.1", _ more: String = "") throws -> SQLServerReader {
        SQLServerReader(try DataAddress("sqlserver://sa:pw@\(host):\(server.port)/shop\(more)"))
    }

    @Test(arguments: [TDSLogin.Encryption.off, .on, .required, .notSupported]) func everyWayOfEncryptingWorks(_ encryption: TDSLogin.Encryption) async throws {
        let server = try await PretendSQLServer(encryption, certificate: PretendSQLServer.certificate(), answer: Self.rows), reader = try reader(server)
        for _ in 0..<2 {
            let found = try await reader.run("select 1 /* one */ ;\n", limit: 5, zone: "UTC")
            #expect(found.columns == ["n", "word"] && found.rows == [[.int(0), .string(String(repeating: "é", count: 300))]])
        }
        let heard = server.heard.withLock { $0 }
        #expect(heard.wasLoginEncrypted == (encryption != .notSupported) && heard.wasBatchEncrypted == [.on, .required].contains(encryption))
        // Each question in its own transaction, taken back after it.
        #expect(heard.batches.count == 7 && heard.batches[2] == "select 1" && heard.batches[3] == "if @@trancount > 0 rollback transaction")
        #expect(heard.transactions == [0, 0, 99, 99, 0, 99, 99])
        await reader.close()
        await server.close()
    }

    @Test func aServerElsewhereHasToEncryptAndProveItself() async throws {
        let files = try PretendSQLServer.certificate()
        let server = try await PretendSQLServer(.on, certificate: files, answer: Self.rows)
        #expect(try await reader(server, "localhost", "?sslmode=verify-full&sslrootcert=\(files.cert)").rows("select 1").count == 1)
        await #expect(throws: DataRefusal(PostgresReader.unverified)) { try await reader(server, "localhost", "?sslmode=verify-full").rows("select 1") }
        await server.close()
        for answer in [TDSLogin.Encryption.off, .notSupported] {
            let plain = try await PretendSQLServer(answer, certificate: files, answer: Self.rows)
            await #expect(throws: DataRefusal("localhost does not offer an encrypted connection, so Noodle did not send the password.")) { try await reader(plain, "localhost", "?sslmode=verify-full").rows("select 1") }
            #expect(plain.heard.withLock { $0.batches.isEmpty && !$0.wasLoginEncrypted })
            await plain.close()
        }
    }

    /// Someone on the way could put words in front of what the real server says once it is encrypted.
    @Test func nothingSaidBeforeTheEncryptionCounts() async throws {
        let files = try PretendSQLServer.certificate()
        let server = try await PretendSQLServer(.on, certificate: files, extra: [4, 1, 0, 9], answer: Self.rows)
        await #expect(throws: DataRefusal.self) { try await reader(server, "localhost", "?sslmode=verify-full&sslrootcert=\(files.cert)").rows("select 1") }
        #expect(server.heard.withLock { $0.batches.isEmpty && !$0.wasLoginEncrypted })
        await server.close()
    }

    @Test func enoughRowsStopTheRest() async throws {
        let server = try await PretendSQLServer(.notSupported, certificate: nil, answer: Self.rows), reader = try reader(server)
        #expect(try await reader.rows("select many", limit: 3).count == 3)
        #expect(server.heard.withLock { $0.stops } == 1)
        #expect(try await reader.rows("select 1").count == 1)
        await server.close()
    }

    @Test func aSlowQuestionStopsAndTheNextOneWorks() async throws {
        let server = try await PretendSQLServer(.notSupported, certificate: nil, answer: Self.rows), reader = try reader(server)
        await #expect(throws: DataRefusal("This took longer than 20 seconds, so it was stopped. A shorter period may help.")) { try await reader.rows("select slow", limit: 1, seconds: 1) }
        let asked = Task { try await reader.rows("select slow", limit: 1, seconds: 15) }
        try await Task.sleep(for: .milliseconds(300))
        asked.cancel()
        await #expect(throws: CancellationError.self) { try await asked.value }
        #expect(server.heard.withLock { $0.stops } == 2)
        #expect(try await reader.rows("select 1").count == 1)
        await server.close()
    }

    @Test func refusalsAreInPlainWords() async throws {
        let server = try await PretendSQLServer(.notSupported, certificate: nil, answer: Self.rows)
        await #expect(throws: DataRefusal("The database answered: Invalid object name 'missing'.")) { try await reader(server).rows("select missing") }
        await server.close()
        for (number, said) in [(18456, "The database refused this user name or password."), (4060, "There is no database named shop on 127.0.0.1, or this login may not use it."), (18452, "The server only takes Windows logins. Noodle needs a SQL login, a name and a password.")] as [(Int32, String)] {
            let closed = try await PretendSQLServer(.notSupported, certificate: nil, login: Made.error(number, "No.") + (number == 4060 ? Made.error(18456, "Login failed.") : []) + Made.done(2))
            await #expect(throws: DataRefusal(said)) { try await reader(closed).rows("select 1") }
            await closed.close()
        }
    }

    /// Azure answers a login with the address of another server, which has to encrypt too.
    @Test func aServerCanSendUsElsewhere() async throws {
        let files = try PretendSQLServer.certificate()
        let real = try await PretendSQLServer(.on, certificate: files, answer: Self.rows)
        let door = try await PretendSQLServer(.on, certificate: files, login: Made.welcome + Made.elsewhere("localhost", UInt16(real.port)) + Made.done())
        #expect(try await reader(door, "localhost", "?sslmode=verify-full&sslrootcert=\(files.cert)").rows("select 1").count == 1)
        #expect(door.heard.withLock { $0.batches.isEmpty })
        // A list that comes later counts for a line that is still open.
        let next = try await PretendSQLServer(.on, certificate: files, login: Made.welcome + Made.elsewhere("LOCALHOST", UInt16(real.port)) + Made.done())
        let isClosed = Mutex(false), later = SQLServerReader(try DataAddress("sqlserver://sa:pw@localhost:\(next.port)/shop?sslmode=verify-full&sslrootcert=\(files.cert)")) { host in if isClosed.withLock({ $0 }) { throw CompanyRefusal.database(host) } }
        #expect(try await later.rows("select 1").count == 1)
        isClosed.withLock { $0 = true }
        await #expect(throws: CompanyRefusal.database("LOCALHOST")) { try await later.rows("select 1") }
        await next.close()
        // The company may not allow the other server. Then it hears nothing, and the refusal says why.
        let before = real.heard.withLock { $0.batches.count }
        let careful = SQLServerReader(try DataAddress("sqlserver://sa:pw@localhost:\(door.port)/shop?sslmode=verify-full&sslrootcert=\(files.cert)")) { throw CompanyRefusal.database($0) }
        await #expect(throws: CompanyRefusal.database("localhost")) { try await careful.rows("select 1") }
        #expect(real.heard.withLock { $0.batches.count } == before)
        // A server on this Mac proves nothing, so the password does not follow.
        await #expect(throws: DataRefusal.self) { try await reader(door).rows("select 1") }
        await door.close()
        await real.close()
    }
}
