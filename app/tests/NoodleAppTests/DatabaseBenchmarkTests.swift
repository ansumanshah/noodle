import Foundation
import SQLite3
import Testing
@testable import NoodleApp

/// Opt in for the public SQLite measurement. No saved connections, running containers or network.
@MainActor @Suite struct DatabaseBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_SQLITE_BENCHMARK"] == "1"))
    func groupedOrders() async throws {
        let folder = Fixture.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("orders.db")
        try populate(file)
        let store = DataStore(id: UUID(), secrets: .memory())
        try await store.connect(file.path, key: "")
        defer { store.disconnect() }
        await store.settle()
        store.workspace.newQuery("SELECT region, COUNT(*), SUM(cents) FROM orders GROUP BY region ORDER BY region")
        let console = try #require(store.workspace.current?.console)
        var samples = [Double]()
        for run in 0..<35 {
            let clock = ContinuousClock()
            let start = clock.now
            store.run(console)
            while console.isRunning {
                try #require(start.duration(to: clock.now) < .seconds(10))
                await Task.yield()
            }
            let elapsed = start.duration(to: clock.now).components
            try #require(console.hasCurrentResult && console.problem == nil && console.round == run + 1)
            let result = try #require(console.output)
            try #require(result.rows.count == 10 && !result.isCut)
            for (region, row) in result.rows.enumerated() {
                // Each group has 100 copies of each of 100 values spaced ten cents apart.
                let total = Int64(10_000 * (495 + region))
                try #require(row.map(\.int) == [Int64(region), 10_000, total])
            }
            if run >= 5 { samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15) }
        }
        print("SQLite samples (ms) \(samples)")
    }

    private func populate(_ url: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE orders(id INTEGER PRIMARY KEY, region INTEGER, cents INTEGER);
        WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<99999)
        INSERT INTO orders SELECT i, i%10, i%1000 FROM n;
        """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
}
