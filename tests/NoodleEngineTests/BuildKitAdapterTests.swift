import Foundation
import Testing
import NoodleEngine
@testable import NoodleAPI
@testable import NoodleCore

@Suite(.tags(.slow)) struct BuildKitAdapterTests {
    struct Fixture {
        let root: URL
        let resources: URL
        let executable: URL
        let archive: URL
        let paths: NoodlePaths

        init() throws {
            root = testFolder.appendingPathComponent("noodle-adapter-" + UUID().uuidString)
            resources = root.appendingPathComponent("dev")
            executable = root.appendingPathComponent("Noodle.app/Contents/MacOS/noodled")
            archive = root.appendingPathComponent("adapter.tar.gz")
            paths = NoodlePaths(root: root.appendingPathComponent("home"), resources: resources)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        }

        func adapter() -> BuildKitAdapter {
            BuildKitAdapter(paths: paths, environment: ["NOODLE_RESOURCES": resources.path], executableURL: executable)
        }

        func binary(_ url: URL, text: String = "#!/bin/sh\nexit 0\n") throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func pack() throws {
            let source = root.appendingPathComponent("source")
            try binary(source.appendingPathComponent(BuildKitAdapter.name))
            try Data("Fixture licenses\n".utf8).write(to: source.appendingPathComponent("BuildKitAdapter-Licenses.txt"))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-czf", archive.path, "-C", source.path, BuildKitAdapter.name, "BuildKitAdapter-Licenses.txt"]
            process.environment = ["COPYFILE_DISABLE": "1"]
            try process.run(); process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }

        func manifest(overrides: [String: Any] = [:]) throws -> Data {
            var pin: [String: Any] = ["version": "0.2.0", "url": archive.absoluteString,
                "size": try Data(contentsOf: archive).count, "sha256": Digest.split(try Digest.sha256(file: archive)).1]
            pin.merge(overrides) { _, new in new }
            let data = try JSONSerialization.data(withJSONObject: ["buildkit": pin])
            try data.write(to: resources.appendingPathComponent("on-demand.json"))
            return data
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    private func waitFor(_ condition: () async throws -> Bool) async throws {
        // Generous: this only waits for the fixture process to start, which is slow when the whole suite runs on a busy Mac.
        guard try await waitUntil(timeout: .seconds(20), condition) else { throw BuildKitAdapterError("fixture timed out") }
    }

    private func stalled(_ fixture: Fixture) throws -> (BuildKitAdapter, URL) {
        try fixture.pack()
        _ = try fixture.manifest()
        let pid = fixture.root.appendingPathComponent("curl.pid")
        let script = fixture.root.appendingPathComponent("curl")
        try fixture.binary(script, text: "#!/bin/sh\necho $$ > '\(pid.path).new' && mv '\(pid.path).new' '\(pid.path)'\nexec /bin/sleep 60\n")
        var adapter = fixture.adapter()
        adapter.curlExecutable = script
        return (adapter, pid)
    }

    @Test func cancellationLeavesOtherWaitersRunningAndStopsTheLastDownload() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let (adapter, pidFile) = try stalled(fixture)
        let downloads = BuildKitAdapterDownloads()
        let first = Task { try await downloads.install(adapter) }
        let second = Task { try await downloads.install(adapter) }
        try await waitFor { await downloads.waiterCount == 2 && FileManager.default.fileExists(atPath: pidFile.path) }
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let start = ContinuousClock.now
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(kill(pid, 0) == 0)
        #expect(await downloads.waiterCount == 1)
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        try await waitFor { kill(pid, 0) != 0 }
        #expect(await downloads.waiterCount == 0)
        // The cancelled install releases its lock and permits an immediate real-file retry.
        _ = try await downloads.install(fixture.adapter())
    }

    @Test func shutdownDrainsARequestWithAStalledAdapterDownloadPromptly() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let (adapter, pidFile) = try stalled(fixture)
        let engine = Engine(paths: fixture.paths)
        let connections = HTTPConnections()
        let request = Task {
            do {
                _ = try await engine.prepareNativeBuildAdapter(using: adapter)
                Issue.record("expected cancellation")
            } catch is CancellationError {
                return
            } catch {
                Issue.record("unexpected error: \(error)")
            }
        }
        connections.addTask(request, id: UUID())
        try await waitFor { FileManager.default.fileExists(atPath: pidFile.path) }
        let start = ContinuousClock.now
        connections.cancelTasks() // DockerServer.stopAccepting uses this before draining tasks.
        await request.value
        #expect(start.duration(to: .now) < .seconds(1))
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitFor { kill(pid, 0) != 0 }
    }

    @Test func cancellationDoesNotWaitForAnotherProcessesInstallLock() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        _ = try fixture.manifest()
        let directory = Tools.directory(fixture.paths).appendingPathComponent("buildkit")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent("install.lock").path, O_CREAT | O_RDWR, 0o600)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let downloads = BuildKitAdapterDownloads()
        let request = Task { try await downloads.install(fixture.adapter()) }
        try await waitFor { await downloads.waiterCount == 1 }
        let start = ContinuousClock.now
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(await downloads.waiterCount == 0)
    }

    @Test func oversizedStreamWithoutALengthIsStoppedAtThePin() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.pack()
        _ = try fixture.manifest(overrides: ["size": 7])
        var adapter = fixture.adapter()
        // An endless decoded body, without any Content-Length information.
        let script = fixture.root.appendingPathComponent("curl")
        try fixture.binary(script, text: "#!/bin/sh\nexec /usr/bin/yes oversized-response\n")
        adapter.curlExecutable = script
        do {
            _ = try adapter.install()
            Issue.record("expected the size limit")
        } catch {
            #expect(error.localizedDescription.contains("exceeds its pinned size of 7 bytes"))
        }
        let directory = Tools.directory(fixture.paths).appendingPathComponent("buildkit")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["install.lock"])
    }
}
