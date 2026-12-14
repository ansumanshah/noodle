import Darwin
import Foundation
import Testing
@testable import NoodleCLI
@testable import NoodleCore
import NoodleModels

@Suite struct ModelUnloadMemoryTests {
    private let gib: UInt64 = 1 << 30

    @Test func restartThresholdUsesBeforeLoadBaselineAndIdleLimit() {
        #expect(!ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: nil, footprintBeforeLoad: 200 << 20, otherModelLoaded: false))
        // Within 1 GiB of the before-load footprint does not restart.
        #expect(!ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: (200 << 20) + gib, footprintBeforeLoad: 200 << 20, otherModelLoaded: false))
        // More than 1 GiB above the before-load footprint restarts.
        #expect(ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: (200 << 20) + gib + 1, footprintBeforeLoad: 200 << 20, otherModelLoaded: false))
        // Another model still loaded never restarts, even with large footprint growth.
        #expect(!ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: 10 * gib, footprintBeforeLoad: 9 * gib + (512 << 20), otherModelLoaded: true))
        #expect(!ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: 11 * gib, footprintBeforeLoad: 9 * gib + (512 << 20), otherModelLoaded: true))
        // No baseline: restarts above 2 GiB only when no model is loaded.
        #expect(!ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: 2 * gib, footprintBeforeLoad: nil, otherModelLoaded: false))
        #expect(ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: 2 * gib + 1, footprintBeforeLoad: nil, otherModelLoaded: false))
        #expect(!ModelMemoryGuard.shouldRestartAfterUnload(
            footprintAfter: 21 * gib, footprintBeforeLoad: nil, otherModelLoaded: true))
    }

    @Test func statusReadsFakeFootprintAndSurfacesRestartNote() throws {
        let (root, store, session) = try makeSession(footprintBeforeLoad: 200 << 20)
        defer { try? FileManager.default.removeItem(at: root) }
        var saved = session
        saved.unloadRestartNote = ModelMemoryGuard.restartedAfterUnloadMessage
        let runner = ModelRunner(store: store, footprint: { _ in 21 * gib }, runCommand: { _, _ in (1, "") })
        try runner.save(saved)

        let status = runner.status()
        #expect(status.residentBytes == 21 * gib)
        #expect(status.memoryNote == "restarted to release memory after unload")
    }

    @Test func guardRestartsOnceWhenIdleWithNothingLoaded() throws {
        let (root, store, session) = try makeSession(footprintBeforeLoad: 200 << 20)
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = ModelRunner(
            store: store,
            footprint: { _ in 21 * gib },
            runCommand: fakeServer(modelsLoaded: false, running: 0)
        )
        try runner.save(session)

        let watch = RunnerWatch()
        let generation = watch.next()
        var killed: [pid_t] = []
        #expect(runner.restartAfterUnloadIfNeeded(session, child: 4242, name: "fixture", generation: generation, watch: watch) {
            killed.append($0)
        })
        #expect(killed == [4242])
        #expect(watch.takeMemoryRestart())
        #expect(runner.status().memoryNote == "restarted to release memory after unload")

        // At most one memory restart per server generation.
        #expect(!runner.restartAfterUnloadIfNeeded(session, child: 4242, name: "fixture", generation: generation, watch: watch) {
            killed.append($0)
        })
        #expect(killed == [4242])
    }

    @Test func guardDoesNotRestartWhileBusy() throws {
        let (root, store, session) = try makeSession(footprintBeforeLoad: 200 << 20)
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = ModelRunner(
            store: store,
            footprint: { _ in 21 * gib },
            runCommand: fakeServer(modelsLoaded: false, running: 1)
        )
        try runner.save(session)

        let watch = RunnerWatch()
        let generation = watch.next()
        var killed: [pid_t] = []
        #expect(!runner.restartAfterUnloadIfNeeded(session, child: 4242, name: "fixture", generation: generation, watch: watch) {
            killed.append($0)
        })
        #expect(killed.isEmpty)
        #expect(!watch.takeMemoryRestart())
        #expect(runner.status().memoryNote == nil)
    }

    @Test func guardDoesNotRestartWithAnotherModelLoaded() throws {
        let (root, store, session) = try makeSession(footprintBeforeLoad: 200 << 20)
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = ModelRunner(
            store: store,
            footprint: { _ in 21 * gib },
            runCommand: fakeServer(modelsLoaded: true, running: 0)
        )
        try runner.save(session)

        let watch = RunnerWatch()
        let generation = watch.next()
        var killed: [pid_t] = []
        #expect(!runner.restartAfterUnloadIfNeeded(session, child: 4242, name: "fixture", generation: generation, watch: watch) {
            killed.append($0)
        })
        #expect(killed.isEmpty)
        #expect(!watch.takeMemoryRestart())
        #expect(runner.status().memoryNote == nil)
    }

    @Test(.enabled(if: RunnerFixture.canBindLoopback, "Requires permission to bind a loopback listener"))
    func stopPreloadsRemainingModelWithoutRestarting() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.install("second", mlx: true)
        try fixture.serve(keepAlive: "5m")

        let endpoint = try fixture.endpoint()
        let loadRequest = try fixture.request(endpoint: endpoint, path: "/v1/load-model", body: ["model": "second"])
        let (_, response) = try waitForURL(loadRequest)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        let store = ModelStore(directory: fixture.home.appendingPathComponent("models", isDirectory: true), customWeights: nil)
        try Data().write(to: store.directory.appendingPathComponent("direct-connection"))
        let runner = ModelRunner(store: store, footprint: { _ in 21 * gib }, runCommand: testRun)
        try runner.stop(allModels: false)

        #expect(fixture.startedPIDs().count == 1)
        let status = try fixture.status()
        #expect(status.phase == .ready)
        #expect(status.memoryNote == nil)
    }

    private func makeSession(footprintBeforeLoad: UInt64?) throws -> (URL, ModelStore, ModelRunner.Session) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-unload-test-\(UUID().uuidString)")
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try Data().write(to: modelsDir.appendingPathComponent("direct-connection"))
        let store = ModelStore(directory: modelsDir, customWeights: nil)
        let identity = try #require(ModelRunner.ProcessIdentity.read(getpid()))
        var session = ModelRunner.Session(
            id: UUID().uuidString,
            model: "fixture",
            host: "127.0.0.1",
            port: 11345,
            executable: "/usr/bin/true",
            backend: .mlx,
            process: identity
        )
        session.footprintBeforeLoad = footprintBeforeLoad
        return (root, store, session)
    }

    private func fakeServer(modelsLoaded: Bool, running: Int) -> @Sendable (String, [String]) -> (code: Int32, out: String) {
        { _, args in
            let url = args.last ?? ""
            if url.hasSuffix("/models") {
                return (0, #"{"data":[{"id":"fixture","loaded":\#(modelsLoaded)}]}"#)
            }
            if url.hasSuffix("/metrics.json") {
                return (0, #"{"counters":{},"gauges":{"requests_running":\#(running),"requests_waiting":0}}"#)
            }
            return (1, "")
        }
    }
}

private func testRun(_ exe: String, _ args: [String]) -> (code: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.environment = ProcessInfo.processInfo.environment
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (127, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

private func waitForURL(_ request: URLRequest) throws -> (Data, URLResponse) {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<(Data, URLResponse), Error>?
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error { result = .failure(error) }
        else if let data, let response { result = .success((data, response)) }
        semaphore.signal()
    }.resume()
    semaphore.wait()
    return try result!.get()
}
