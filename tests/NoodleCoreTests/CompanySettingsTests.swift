import Foundation
import Testing
@testable import NoodleCore

@Suite struct CompanySettingsTests {
    private func settings(_ values: [CompanySettings.Key: Any]) -> CompanySettings { CompanySettings { values[$0] } }

    @Test func nothingIsManagedWithoutAProfile() {
        #expect(!settings([:]).isManaged && settings([:]).summary.isEmpty)
        #expect(settings([:]).allows(databaseHosts: ["db.example.com"]))
        // What a person sets with `defaults` is not forced, and on this Mac nothing is.
        #expect(!CompanySettings.current.isManaged)
    }

    @Test func aValueOfTheWrongKindIsTheStrictChoice() {
        #expect(settings([.cloudAI: "maybe"]).isCloudAIOff && settings([.updates: true]).areUpdatesOff)
        #expect(settings([.cloudAI: 0]).isCloudAIOff)
        #expect(!settings([.cloudAI: false]).isCloudAIOff)
        #expect(settings([.allowedDatabases: "db.example.com"]).allowedDatabases == [])
        #expect(!settings([.allowedDatabases: 7]).allows(databaseHosts: ["db.example.com"]))
    }

    @Test func onlyNamedHostsAreAllowed() {
        let company = settings([.allowedDatabases: ["DB.example.com", "*.prod.example.com", "files"]])
        #expect(company.allows(databaseHosts: ["db.example.com."]) && company.allows(databaseHosts: ["a.prod.example.com"]) && company.allows(databaseHosts: ["files"]))
        for host in ["prod.example.com", ".prod.example.com", "evilprod.example.com", "db.example.com.evil.com", "127.0.0.1", ""] {
            #expect(!company.allows(databaseHosts: [host]), "\(host)")
        }
        // One server of a cluster that is not allowed is enough.
        #expect(!company.allows(databaseHosts: ["db.example.com", "elsewhere.com"]) && !company.allows(databaseHosts: []))
    }

    @Test func portsStayOnThisMac() throws {
        let company = settings([.localPorts: true])
        for (asked, given) in [("", "127.0.0.1"), ("0.0.0.0", "127.0.0.1"), ("::", "::1"), ("127.0.0.2", "127.0.0.2")] { #expect(try company.portAddress(asked) == given) }
        #expect(try settings([:]).portAddress("0.0.0.0") == "0.0.0.0")
        for address in ["192.168.1.4", "127.evil", "::ffff:192.168.1.4", "128.0.0.1"] {
            #expect(throws: CompanyRefusal.ports(address)) { try company.portAddress(address) }
        }
    }

    @Test func updatesBelongToTheCompany() async {
        let config = UpdateConfig(feedBase: "https://updates.invalid/feed", publicKey: "", currentBuild: 1, currentVersion: "1")
        await CompanySettings.$testing.withValue(settings([.updates: true])) {
            await #expect(throws: CompanyRefusal.updates) { try await UpdateClient.check(config) }
            #expect(throws: CompanyRefusal.updates) { try UpdateInstaller.preflightInstall(target: URL(fileURLWithPath: "/x"), paths: NoodlePaths(root: URL(fileURLWithPath: "/nowhere"))) }
        }
    }
}

@Suite struct DatabaseRecordTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "noodle-record-\(UUID().uuidString)", directoryHint: .isDirectory)
    private func opening(_ name: String) -> DatabaseOpening {
        DatabaseOpening(time: Date(timeIntervalSince1970: 1_800_000_000), by: .agent, kind: "PostgreSQL", host: "db", database: name, allowed: true)
    }

    @Test func theNewestComesFirstAndOnlyItsOwnerCanReadIt() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = DatabaseRecord(folder: folder)
        #expect(record.latest(5).isEmpty)
        // A line break in a name stays inside its line.
        for name in ["a", "b\n{}", "c"] { record.add(opening(name)) }
        #expect(record.latest(2) == [opening("c"), opening("b\n{}")] && record.latest(9).count == 3)
        let mode = try FileManager.default.attributesOfItem(atPath: #require(record.file).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aFullRecordMovesAsideAndIsStillRead() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = DatabaseRecord(folder: folder), file = try #require(record.file)
        record.add(opening("first"))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: "\n"), count: DatabaseRecord.mostBytes))
        try handle.close()
        record.add(opening("next"))
        #expect(record.latest(5).map(\.database) == ["next", "first"])
    }

    /// Every one that finds the file full would move it aside, and the second one the new file over the old.
    @Test func manyAtOnceLoseNothingWhenTheRecordIsFull() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = DatabaseRecord(folder: folder), file = try #require(record.file)
        record.add(opening("first"))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: "\n"), count: DatabaseRecord.mostBytes))
        try handle.close()
        let openings = (0..<40).map { opening(String($0)) }
        await withTaskGroup(of: Void.self) { group in for one in openings { group.addTask { record.add(one) } } }
        #expect(Set(record.latest(99).map(\.database)) == Set(openings.map(\.database) + ["first"]))
    }

    @Test func aRecordIsNeverWrittenThroughALink() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = DatabaseRecord(folder: folder), target = folder.appending(path: "target")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: #require(record.file), withDestinationURL: target)
        record.add(opening("a"))
        #expect(try Data(contentsOf: target).isEmpty)
    }
}
