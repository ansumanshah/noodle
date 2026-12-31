import Darwin
import Foundation
import Testing
@testable import NoodleCore
import NoodleModels

@Suite struct LocalModelLaunchTests {
    @Test(arguments: ["run", "serve"], [false, true])
    func policyChangePreservesActiveRunnerAndKey(command: String, legacy: Bool) throws {
        let fixture = try RunnerFixture(needsListener: false)
        defer { fixture.cleanUp() }
        let active = Process()
        active.executableURL = URL(fileURLWithPath: "/bin/sleep")
        active.arguments = ["60"]
        try active.run()
        defer {
            if active.isRunning { active.terminate() }
            active.waitUntilExit()
        }
        try fixture.recordActiveSession(pid: active.processIdentifier, keepAlive: legacy ? nil : .default)
        let sessionFile = fixture.home.appendingPathComponent("models/session.json")
        let keyFile = fixture.home.appendingPathComponent("models/key")
        let session = try Data(contentsOf: sessionFile)
        let key = try Data(contentsOf: keyFile)
        let result = fixture.command([command, "fixture", "--keep-alive", "1h"])
        #expect(result.code != 0 && result.output.contains("noodle model stop"))
        #expect(active.isRunning)
        #expect(try Data(contentsOf: sessionFile) == session)
        #expect(try Data(contentsOf: keyFile) == key)
    }

    @Test(arguments: ["/tmp/model-scratch/arm64-apple-macosx/release/NoodleEngineTests.xctest",
                      "/tmp/model-scratch/arm64-apple-macosx/debug/NoodleEngineTests.xctest"])
    func executableFollowsActiveProducts(_ path: String) {
        let bundle = URL(fileURLWithPath: path)
        let expected = bundle.deletingLastPathComponent().appendingPathComponent("noodle")
        #expect(RunnerFixture.executableURL(testBundle: bundle, override: nil) == expected)
        #expect(RunnerFixture.executableURL(testBundle: bundle, override: "/tmp/explicit-noodle").path == "/tmp/explicit-noodle")
    }

    @Test(arguments: zip(["5m", "0", "-1", "250ms", "1.001s"], ["300", "1", "off", "1", "2"]))
    func execsSharedEngineWithIdleEviction(text: String, expected: String) throws {
        let fixture = try RunnerFixture(needsListener: false)
        defer { fixture.cleanUp() }
        let (arguments, pid, recordedPID) = try fixture.captureLaunch(keepAlive: .init(text))
        if expected == "off" {
            #expect(!arguments.contains("--idle-evict-secs"))
        } else {
            let index = try #require(arguments.firstIndex(of: "--idle-evict-secs"))
            #expect(arguments[index + 1] == expected)
        }
        #expect(arguments[try #require(arguments.firstIndex(of: "--port")) + 1] == String(fixture.port))
        #expect(arguments.contains("--model-dir") && arguments.contains("--api-key-strict"))
        #expect(!arguments.contains("--model"))
        #expect(pid == recordedPID, "The runtime must be a child of the launch process, which supervises it")
    }
}

/// Loopback HTTP fixtures, synthetic GGUF headers, and the built CLI. No weights or network downloads.
@Suite(.tags(.slow), .enabled(if: RunnerFixture.canBindLoopback, "Requires permission to bind a loopback listener"))
struct LocalModelRunnerTests {
    @Test func serveRefusesAModelOverTheBudgetUnlessTurnedOff() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        // Sparse: a terabyte of weights that takes no disk.
        let weights = try FileHandle(forWritingTo: fixture.home.appendingPathComponent("models/weights/fixture.gguf"))
        try weights.truncate(atOffset: 1 << 40)
        try weights.close()
        let refused = fixture.command(["serve", "fixture", "--port", String(fixture.port)], environment: ["NOODLE_MODEL_BUDGET": "on"])
        #expect(refused.code != 0 && refused.output.contains("too big for this Mac"))
        #expect(fixture.startedPIDs().isEmpty)
        try fixture.serve(keepAlive: "5m")
    }

    @Test func stopDoesNotReselectAModelReloadedByAConcurrentRequest() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m")
        try Data().write(to: fixture.home.appendingPathComponent("reload-on-unload"))
        #expect(fixture.command(["stop"]).code == 0)
        #expect(try fixture.status().phase == .stopped)
    }

    @Test func crashedRuntimeIsRestartedAndCounted() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m", environment: ["NOODLE_MODEL_RESTART_BASE_DELAY": "0.05"])
        try Data().write(to: fixture.home.appendingPathComponent("crash-now"))
        let restarted = fixture.eventually { (try? fixture.status())?.restarts == 1 && fixture.startedPIDs().count == 2 }
        #expect(restarted)
        #expect(try fixture.status().lastCrash != nil)
    }

    @Test func stopKillsARuntimeWhoseSupervisorWasKilled() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m")
        let runtime = try #require(fixture.startedPIDs().last)
        kill(try fixture.supervisorPID(), SIGKILL)
        #expect(fixture.eventually { (try? fixture.status().phase) == .stopped })
        #expect(kill(runtime, 0) == 0, "the orphan keeps running until Stop")
        #expect(fixture.command(["stop"]).code == 0)
        #expect(fixture.eventually { kill(runtime, 0) != 0 })
    }

    /// llama.cpp saves its open chats on the first signal and quits at once on a second.
    @Test func stopSignalsTheRuntimeOnce() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m")
        #expect(fixture.command(["stop"]).code == 0)
        #expect(try String(contentsOf: fixture.home.appendingPathComponent("stop-signals"), encoding: .utf8) == "1")
    }

    @Test func terminateDuringBackoffExitsPromptly() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m", environment: ["NOODLE_MODEL_RESTART_BASE_DELAY": "30"])
        let supervisor = try fixture.supervisorPID()
        try Data().write(to: fixture.home.appendingPathComponent("crash-now"))
        #expect(fixture.eventually { (try? fixture.status())?.restarts == 1 })
        kill(supervisor, SIGTERM)
        #expect(fixture.eventually(seconds: 3) { kill(supervisor, 0) != 0 })
    }

    @Test func ggufAndMLXShareAProcessAndKeyUntilTheLastModelStops() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m")
        let endpoint = try fixture.endpoint()
        let sessionFile = fixture.home.appendingPathComponent("models/session.json")
        let before = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sessionFile)) as? [String: Any])
        // Import after startup so serving it also proves the running registry was rescanned.
        try fixture.install("second", mlx: true)
        let served = fixture.command(["serve", "second", "--port", String(fixture.port)])
        try #require(served.code == 0, Comment(rawValue: served.output))
        #expect(try fixture.status().model == "second")
        #expect(try fixture.endpoint().apiKey == endpoint.apiKey)
        let after = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sessionFile)) as? [String: Any])
        #expect(after["id"] as? String == before["id"] as? String)
        #expect((after["process"] as? [String: Int]) == (before["process"] as? [String: Int]))
        #expect(fixture.command(["run", "fixture", "hello"]).output.contains("fixture reply: fixture"))
        #expect(fixture.command(["run", "second", "hello"]).output.contains("fixture reply: second"))
        #expect(fixture.command(["rm", "fixture"]).code != 0, "A resident nonselected model keeps its weights.")
        #expect(fixture.command(["stop"]).code == 0)
        #expect(try fixture.status().model == "fixture")
        #expect(try fixture.endpoint().apiKey == endpoint.apiKey)
        #expect(fixture.command(["stop"]).code == 0)
        #expect(try fixture.status().phase == .stopped)
    }

    @Test func failedPreloadKeepsTheExistingModelProcessAndCredentials() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m")
        try fixture.install("fail")
        let endpoint = try fixture.endpoint()
        let sessionFile = fixture.home.appendingPathComponent("models/session.json")
        let before = try Data(contentsOf: sessionFile)
        let result = fixture.command(["serve", "fail", "--port", String(fixture.port)])
        #expect(result.code != 0)
        #expect(try Data(contentsOf: sessionFile) == before)
        #expect(try fixture.status().model == "fixture")
        #expect(try fixture.endpoint().apiKey == endpoint.apiKey)
    }

    @Test func policyChangePreservesAnActiveResponseAndCredentials() async throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "5m")
        let endpoint = try fixture.endpoint()
        let sessionFile = fixture.home.appendingPathComponent("models/session.json")
        let originalSession = try Data(contentsOf: sessionFile)
        let request = try fixture.request(endpoint: endpoint, path: "v1/chat/completions",
            body: ["model": "fixture", "messages": [], "stream": true])
        let response = Task { try await URLSession.shared.data(for: request) }
        defer { response.cancel() }
        let release = fixture.home.appendingPathComponent("release-response")
        defer { try? Data().write(to: release) }
        try await waitUntil(timeout: .seconds(5)) { FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("request-active").path) }
        try #require(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("request-active").path))
        for command in ["run", "serve"] {
            let result = fixture.command([command, "fixture", "--keep-alive", "1h"] +
                (command == "serve" ? ["--port", String(fixture.port)] : []))
            #expect(result.code != 0 && result.output.contains("noodle model stop"))
        }
        #expect(try Data(contentsOf: sessionFile) == originalSession)
        #expect(try fixture.endpoint().apiKey == endpoint.apiKey)
        try Data().write(to: release)
        let (data, result) = try await response.value
        #expect((result as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("[DONE]"))
        #expect(try fixture.endpoint().apiKey == endpoint.apiKey)
    }

    @Test func negativeDurationKeepsServingAndStopStillWorks() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try fixture.serve(keepAlive: "-1")
        #expect(try fixture.status().phase == .ready)
        #expect(fixture.command(["stop"]).code == 0)
        #expect(try fixture.status().phase == .stopped)
    }

    @Test func commandLineOverridesEnvironmentAndRejectsBadOptionsBeforePull() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        for arguments in [["run", "missing", "--keep-alive", "bad"],
                          ["serve", "missing", "--keep-alive"],
                          ["run", "missing", "--keep-alive", "5m", "--keep-alive", "0"]] {
            let result = fixture.command(arguments)
            #expect(result.code != 0 && result.output.contains("keep-alive"))
        }
        let served = fixture.command(["serve", "fixture", "--port", String(fixture.port), "--keep-alive=-1"],
                                     environment: ["NOODLE_MODEL_KEEP_ALIVE": "invalid"])
        #expect(served.code == 0)
        #expect(try fixture.status().phase == .ready)
    }

    @Test func aVoiceModelPulledWithoutItsVoiceSaysHowToGetIt() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        let reference = try LocalModelHuggingFace.Reference("hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M")
        let bundle = fixture.home.appendingPathComponent("models/weights/huggingface/\(reference.storageKey)")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let data = Data("GGUF".utf8) + Data(repeating: 0, count: 24)
        try data.write(to: bundle.appendingPathComponent("model.gguf"))
        let old = try LocalModelHuggingFace.Receipt(logicalID: reference.id, revision: String(repeating: "a", count: 40),
            filename: "fixture.Q4_K_M.gguf", sha256: Digest.sha256(data), bytes: UInt64(data.count))
        try JSONEncoder().encode(old).write(to: bundle.appendingPathComponent("receipt.json"))
        let pull = fixture.command(["pull", reference.id])
        #expect(pull.code != 0 && pull.output.contains("Remove it, then pull it again"))
    }

    @Test func huggingFaceReceiptSupportsPullRunListAndRemoveOffline() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        let reference = try LocalModelHuggingFace.Reference("hf.co/Fixture/Repo:q4_k_m")
        let bundle = fixture.home.appendingPathComponent("models/weights/huggingface/\(reference.storageKey)")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let data = Data("GGUF".utf8) + Data(repeating: 0, count: 24)
        let target = bundle.appendingPathComponent("model.gguf")
        try data.write(to: target)
        let receipt = try LocalModelHuggingFace.Receipt(logicalID: reference.id, revision: String(repeating: "a", count: 40),
            filename: "fixture.Q4_K_M.gguf", sha256: Digest.sha256(data), bytes: UInt64(data.count))
        try JSONEncoder().encode(receipt).write(to: bundle.appendingPathComponent("receipt.json"))
        let pull = fixture.command(["pull", "hf.co/Fixture/Repo:q4_k_m", "--progress-json"])
        #expect(pull.code == 0)
        let progress = try pull.output.split(separator: "\n").map {
            try JSONDecoder().decode(LocalModelPullProgress.self, from: Data($0.utf8))
        }
        #expect(progress.map(\.phase) == [.verifying, .installed])
        let listing = fixture.command(["list", "--json"])
        let models = try JSONDecoder().decode([LocalModel].self, from: Data(listing.output.utf8))
        #expect(models.contains { $0.id == reference.id && $0.installed && $0.backend == .llamaCPP })
        let serve = fixture.command(["serve", "hf.co/Fixture/Repo:q4_k_m", "--port", String(fixture.port), "--keep-alive", "-1"])
        try #require(serve.code == 0, Comment(rawValue: serve.output))
        #expect(fixture.command(["run", reference.id, "hello"]).output.contains("fixture reply"))
        #expect(fixture.command(["rm", reference.id]).code != 0)
        #expect(fixture.command(["stop"]).code == 0)
        var corrupted = data
        corrupted[corrupted.count - 1] = 1
        try corrupted.write(to: target)
        let rejected = fixture.command(["pull", reference.id, "--progress-json"])
        #expect(rejected.code != 0 && rejected.output.contains("differ from their receipt"))
        #expect(fixture.command(["rm", "hf.co/Fixture/Repo:q4_k_m"]).code == 0)
        #expect(!FileManager.default.fileExists(atPath: bundle.path))
    }
}
