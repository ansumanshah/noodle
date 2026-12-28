import Foundation
import Testing
@testable import NoodleEngine

@Suite struct EngineCommandLineTests {
    private func folder(_ files: [String]) throws -> URL {
        let root = testFolder.appendingPathComponent("noodle-command-" + UUID().uuidString)
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #expect(FileManager.default.createFile(atPath: url.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        }
        return root.resolvingSymlinksInPath()
    }

    /// `noodle` beside the engine in the app is the app itself on a disk that ignores case.
    @Test func theAppsEngineUsesTheCommandAndNeverTheApp() throws {
        let app = try folder(["Contents/MacOS/Noodle", "Contents/MacOS/noodled", "Contents/Helpers/noodle"])
        defer { try? FileManager.default.removeItem(at: app) }
        let found = Engine.commandLineURL(executable: app.appendingPathComponent("Contents/MacOS/noodled"))
        #expect(found?.path == app.appendingPathComponent("Contents/Helpers/noodle").path)
    }

    @Test func anAppWithoutTheCommandFindsNothing() throws {
        let app = try folder(["Contents/MacOS/Noodle", "Contents/MacOS/noodled"])
        defer { try? FileManager.default.removeItem(at: app) }
        #expect(Engine.commandLineURL(executable: app.appendingPathComponent("Contents/MacOS/noodled")) == nil)
    }

    /// The test runner has no `noodle` command, so a lookup by name beside the program would still give a path here.
    @Test func dockerModelRunnerUsesTheSameLookup() {
        #expect(DockerModelCommand(home: URL(fileURLWithPath: "/tmp")).executable == Engine.commandLineURL())
    }

    @Test func aBuildFolderUsesTheCommandBesideTheEngine() throws {
        let build = try folder(["noodled", "noodle"])
        defer { try? FileManager.default.removeItem(at: build) }
        #expect(Engine.commandLineURL(executable: build.appendingPathComponent("noodled"))?.path == build.appendingPathComponent("noodle").path)
    }
}
