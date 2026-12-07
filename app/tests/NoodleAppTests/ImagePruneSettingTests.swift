import Foundation
import Testing
import NoodleCore

@Suite struct ImagePruneSettingTests {
    private func home() throws -> NoodlePaths {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return NoodlePaths(root: root)
    }

    @Test func writesTheDaysAndKeepsOtherSettings() throws {
        let paths = try home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try Data(#"{"cpus": 3, "memory_mib": 2048, "approved_directories": [], "host_loopback": false}"#.utf8)
            .write(to: paths.settingsFile)
        try VMSettings.setImagePruneDays(7, paths: paths)
        var settings = VMSettings.load(paths: paths, environment: [:])
        #expect(settings.imagePruneDays == 7 && settings.cpus == 3 && settings.memoryMiB == 2048 && settings.hostLoopback == false)
        try VMSettings.setImagePruneDays(nil, paths: paths)
        settings = VMSettings.load(paths: paths, environment: [:])
        #expect(settings.imagePruneDays == nil && settings.cpus == 3)
    }

    @Test func refusesAFileItCannotRead() throws {
        let paths = try home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try Data("{ not json".utf8).write(to: paths.settingsFile)
        #expect(throws: Error.self) { try VMSettings.setImagePruneDays(7, paths: paths) }
        #expect(try String(contentsOf: paths.settingsFile, encoding: .utf8) == "{ not json")
    }
}
