import Foundation
import NoodleCore
import Testing
@testable import NoodleData

private let settings = ProcessInfo.processInfo.environment

/// A real RabbitMQ and a real S3 server, filled by `bench/ask-your-data/services.sh`. Each is off unless its address is given.
@Suite struct ServiceLiveTests {
    @Test(.enabled(if: settings["NOODLE_DATA_RABBIT"] != nil)) func queuesAreCountedAndLeftAlone() async throws {
        let text = settings["NOODLE_DATA_RABBIT"] ?? "", reader = try DataAddress(text).reader(), schema = try await reader.schema()
        #expect(Set(schema.tables.map(\.relation)).isSuperset(of: ["queues", "exchanges", "bindings"]))
        // The server counts every five seconds.
        var rows = try await reader.rows("select name, messages from queues order by name")
        for _ in 0..<4 where rows != Self.queues { try await Task.sleep(for: .seconds(6)); rows = try await reader.rows("select name, messages from queues order by name") }
        #expect(rows == Self.queues)
        #expect(try await reader.rows("select source, destination from bindings where source = 'orders'") == [[.string("orders"), .string("receipts")]])
        #expect(try await reader.canWrite() == true)
        await reader.close()

        var parts = try #require(URLComponents(string: text))
        (parts.user, parts.password) = ("noodle_reader", "choose-a-password")
        let careful = try DataAddress(parts.string ?? "").reader()
        #expect(try await careful.rows("select count(*) from queues") == [[.int(3)]])
        #expect(try await careful.canWrite() != true)
        await careful.close()
        parts.password = "wrong"
        await #expect(throws: DataRefusal.self) { try await DataAddress(parts.string ?? "").reader().schema() }
    }
    private static let queues: [[JSONValue]] = [[.string("empty"), .int(0)], [.string("mail"), .int(3)], [.string("receipts"), .int(1)]]

    @Test(.enabled(if: settings["NOODLE_DATA_S3"] != nil)) func filesAreListedToTheEnd() async throws {
        let text = settings["NOODLE_DATA_S3"] ?? ""
        for address in [text, text + "/photos"] {
            let reader = try DataAddress(address).reader(), schema = try await reader.schema()
            #expect(schema.table("photos")?.rows == 2101 && schema.table("photos")?.time == "modified_at", "\(schema.tables.map(\.name))")
            #expect(try await reader.rows("select file_type, count(*), sum(bytes) from photos group by file_type order by file_type") == [[.string("jpg"), .int(2100), .int(210_000)], [.string("png"), .int(1), .int(100)]])
            #expect(try await reader.rows("select key from photos where folder = ''") == [[.string("café & tea+milk.PNG")]])
            await reader.close()
        }
        await #expect(throws: DataRefusal("There is no bucket named gone.")) { try await DataAddress(text + "/gone").reader().schema() }
        await #expect(throws: DataRefusal("The server refused this access key or its secret.")) { try await DataAddress(text.replacingOccurrences(of: "practice-secret", with: "wrong-secret")).reader().schema() }
    }
}
