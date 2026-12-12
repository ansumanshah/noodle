import Foundation
import Testing
import NoodleEngine
@testable import NoodleAPI
@testable import NoodleCore

/// Pinned manifest, archive and cache checks for `BuildKitAdapterTests`.
extension BuildKitAdapterTests {
    @Test func sameVersionArchiveCannotReplacePublishedBytes() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let source = fixture.root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let binary = source.appendingPathComponent(BuildKitAdapter.name)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        try Data("fixture licenses".utf8).write(to: source.appendingPathComponent("BuildKitAdapter-Licenses.txt"))
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/build-buildkit-adapter.sh")
        let archive = fixture.root.appendingPathComponent("Noodle-0.2.0-buildkit-darwin-arm64.tar.gz")
        func pack() throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path, source.path, "--archive", archive.path]
            process.environment = ProcessInfo.processInfo.environment.merging(["NOODLE_SIGN_IDENTITY": "-", "NOODLE_TIMESTAMP": "0"]) { _, new in new }
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(try pack() == 0)
        let original = try Digest.sha256(file: archive)
        try FileManager.default.removeItem(at: binary)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: binary)
        #expect(try pack() != 0)
        #expect(try Digest.sha256(file: archive) == original)
    }

    @Test func parsesSealedManifestAndRejectsInvalidPins() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        let pin = try BuildKitAdapterPin.decode(fixture.manifest())
        #expect(pin.version == "0.2.0")
        #expect(pin.url == fixture.archive)
        #expect(pin.size == Int64(try Data(contentsOf: fixture.archive).count))
        let invalidPins: [[String: Any]] = [
            ["version": ""], ["size": 0], ["size": -1], ["size": "100"],
            ["sha256": "broken"], ["sha256": String(repeating: "A", count: 64)],
            ["url": "http://example.com/adapter.tar.gz"], ["url": "ftp://localhost/adapter"],
            ["url": "https://user:password@example.com/adapter.tar.gz"]
        ]
        for invalid in invalidPins {
            let data = try fixture.manifest(overrides: invalid)
            #expect(throws: (any Error).self) { try BuildKitAdapterPin.decode(data) }
        }
        #expect(throws: (any Error).self) { try BuildKitAdapterPin.decode(Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try BuildKitAdapterPin.decode(Data("{".utf8)) }
    }

    @Test func verifiesLengthAndHashBeforeExtraction() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        let pin = try BuildKitAdapterPin.decode(fixture.manifest())
        try pin.verify(fixture.archive)
        let original = try Data(contentsOf: fixture.archive)
        try original.dropLast().write(to: fixture.archive)
        #expect(throws: (any Error).self) { try pin.verify(fixture.archive) }
        var changed = original
        changed[changed.startIndex] ^= 0xff
        try changed.write(to: fixture.archive)
        #expect(throws: (any Error).self) { try pin.verify(fixture.archive) }
        // A valid pin for non-tar bytes still cannot produce an installed executable.
        _ = try fixture.manifest()
        #expect(throws: (any Error).self) { try fixture.adapter().install() }
        #expect(try fixture.adapter().executable() == nil)
    }

    @Test func lookupPrefersDevelopmentThenLegacyBundleThenVerifiedCache() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        _ = try fixture.manifest()
        let adapter = fixture.adapter()
        #expect(try adapter.executable() == nil)
        let downloaded = try adapter.install()
        #expect(try adapter.executable() == downloaded)
        let legacy = fixture.executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Helpers/" + BuildKitAdapter.name)
        try fixture.binary(legacy)
        #expect(try adapter.executable() == legacy)
        let development = fixture.resources.appendingPathComponent(BuildKitAdapter.name)
        try fixture.binary(development)
        #expect(try adapter.executable() == development)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: development.path)
        #expect(try adapter.executable() == legacy)
        try FileManager.default.removeItem(at: fixture.resources.appendingPathComponent("on-demand.json"))
        #expect(try adapter.install() == legacy) // old bundles need no manifest or network
    }

    @Test func resolvesManifestThroughInstalledCLISymlink() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        let data = try fixture.manifest()
        let contents = fixture.executable.deletingLastPathComponent().deletingLastPathComponent()
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try data.write(to: resources.appendingPathComponent("on-demand.json"))
        let cli = contents.appendingPathComponent("Helpers/noodle")
        try fixture.binary(cli)
        let link = fixture.root.appendingPathComponent("noodle")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: cli)
        let adapter = BuildKitAdapter(paths: NoodlePaths(root: fixture.paths.root), environment: [:], executableURL: link)
        #expect(try adapter.pin().url == fixture.archive)
        #expect(try adapter.install().path.hasPrefix(Tools.directory(fixture.paths).path))
    }

    @Test func installRejectsWrongSizeAndHash() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        let invalidPins: [[String: Any]] = [["size": 1], ["sha256": String(repeating: "0", count: 64)]]
        for overrides in invalidPins {
            _ = try fixture.manifest(overrides: overrides)
            #expect(throws: BuildKitAdapterError.self) { try fixture.adapter().install() }
            #expect(try fixture.adapter().executable() == nil)
        }
    }

    @Test func reusesVerifiedCacheAndRefetchesCorruptOrPartialFiles() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        _ = try fixture.manifest()
        let adapter = fixture.adapter()
        var downloads = 0
        let binary = try adapter.install { _ in downloads += 1 }
        #expect(downloads == 1)
        #expect(try adapter.install { _ in downloads += 1 } == binary)
        #expect(downloads == 1)
        try Data("corrupt".utf8).write(to: binary)
        #expect(try adapter.executable() == nil)
        #expect(try adapter.install { _ in downloads += 1 } == binary)
        #expect(downloads == 2)
        let archive = binary.deletingLastPathComponent().appendingPathComponent("archive.tar.gz")
        try Data([0]).write(to: archive)
        #expect(try adapter.executable() == nil)
        _ = try adapter.install { _ in downloads += 1 }
        #expect(downloads == 3)
        let licenses = binary.deletingLastPathComponent().appendingPathComponent("BuildKitAdapter-Licenses.txt")
        try Data("damaged notice".utf8).write(to: licenses)
        _ = try adapter.install { _ in downloads += 1 }
        #expect(downloads == 4)
        #expect(try String(contentsOf: licenses, encoding: .utf8) == "Fixture licenses\n")
        try FileManager.default.removeItem(at: fixture.archive)
        #expect(try adapter.install() == binary) // no upstream file is needed after install
        #expect(binary.path.hasPrefix(Tools.directory(fixture.paths).path + "/"))
    }

    @Test func failedDownloadNamesURLAndLeavesNoPartialInstall() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        _ = try fixture.manifest()
        try FileManager.default.removeItem(at: fixture.archive)
        do {
            _ = try fixture.adapter().install()
            Issue.record("missing fixture archive should fail")
        } catch {
            #expect(error.localizedDescription.contains(fixture.archive.absoluteString))
            #expect(error.localizedDescription.contains("noodle tools install " + BuildKitAdapter.toolName))
        }
        #expect(try fixture.adapter().executable() == nil)
        let directory = Tools.directory(fixture.paths).appendingPathComponent("buildkit")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["install.lock"])
    }
}
