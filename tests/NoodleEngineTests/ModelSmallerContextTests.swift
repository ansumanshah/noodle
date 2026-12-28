import Foundation
import NoodleModels
import Testing
@testable import NoodleCLI

/// Loads that run out of memory for their context, on the fake runtime: `context-limit` is the largest one it accepts.
@Suite(.tags(.slow), .enabled(if: RunnerFixture.canBindLoopback, "Requires permission to bind a loopback listener"))
struct ModelSmallerContextTests {
    private func limit(_ tokens: Int, in fixture: RunnerFixture) throws {
        try Data(String(tokens).utf8).write(to: fixture.home.appendingPathComponent("context-limit"))
    }

    private func serve(_ fixture: RunnerFixture, _ id: String = "fixture", _ options: [String] = []) -> (code: Int32, output: String) {
        fixture.command(["serve", id, "--port", String(fixture.port)] + options)
    }

    @Test func aLoadStepsItsContextDownUntilItFitsAndSaysSo() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try limit(10_000, in: fixture)
        let served = serve(fixture)
        try #require(served.code == 0, Comment(rawValue: served.output))
        #expect(served.output.contains("Trying 8192"))
        let status = try fixture.status()
        #expect(status.phase == .ready && status.contextTokens == 8192 && status.fullContextTokens == 32768)
        #expect(fixture.command(["status"]).output.contains("8192 tokens instead of 32768"))
        // A restart for a new key keeps the context that fits.
        #expect(fixture.command(["key", "--rotate"]).code == 0)
        #expect(try fixture.status().contextTokens == 8192)
        // The next start tries the full one again.
        #expect(fixture.command(["stop"]).code == 0)
        try FileManager.default.removeItem(at: fixture.home.appendingPathComponent("context-limit"))
        #expect(serve(fixture).code == 0)
        #expect(try fixture.status().contextTokens == 32768)
        #expect(try fixture.status().fullContextTokens == nil)
    }

    @Test func aContextThePersonChoseIsNeverReduced() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try limit(10_000, in: fixture)
        let served = serve(fixture, "fixture", ["--min-context", "32768"])
        #expect(served.code != 0 && !served.output.contains("Trying"))
        #expect(fixture.startedPIDs().count == 1)
        // A smaller choice leaves room to step down to it, not past it.
        #expect(serve(fixture, "fixture", ["--min-context", "12000"]).output.contains("Trying 16384"))
        #expect(try fixture.status().phase == .stopped)
    }

    @Test func aLoadThatFitsNowhereFailsAfterTheSmallestContext() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try limit(100, in: fixture)
        let served = serve(fixture)
        #expect(served.code != 0 && served.output.contains("short on memory"))
        #expect(fixture.startedPIDs().count == 4, "32768, 16384, 8192 and 4096")
    }

    @Test func aRefusalForTheWeightsKeepsTheContext() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.home.appendingPathComponent("weights-refused"))
        #expect(serve(fixture).code != 0)
        #expect(fixture.startedPIDs().count == 1)
    }

    @Test func aChatWhoseModelNoLongerLoadsGetsASmallerContext() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        #expect(serve(fixture).code == 0)
        try limit(16384, in: fixture)
        let reply = fixture.command(["run", "fixture", "hello"])
        #expect(reply.output.contains("fixture reply: fixture") && reply.output.contains("Trying 16384"))
        #expect(try fixture.status().fullContextTokens == 32768)
        // Asked again when the model is loaded and already smaller, it changes nothing.
        #expect(fixture.command(["_smaller-context", "fixture"]).code == 0)
        #expect(try fixture.status().contextTokens == 16384)
    }

    @Test func theChosenContextOutlivesTheStart() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        #expect(serve(fixture, "fixture", ["--min-context", "20000"]).code == 0)
        try limit(16384, in: fixture)
        let stepped = fixture.command(["_smaller-context", "fixture"])
        #expect(stepped.code != 0 && stepped.output.contains("20000 were asked for"))
        #expect(try fixture.status().contextTokens == 32768)
        // A chat that has to load the model again keeps it too.
        let reply = fixture.command(["run", "fixture", "hello"])
        #expect(reply.code != 0 && !reply.output.contains("Trying"))
        #expect(fixture.startedPIDs().count == 1)
    }

    @Test func anotherLoadedModelIsNotRestartedAndASmallContextIsNotPassedOn() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        #expect(serve(fixture).code == 0)
        try fixture.install("second")
        try limit(16384, in: fixture)
        #expect(serve(fixture, "second").code != 0)
        #expect(try fixture.status().model == "fixture")
        #expect(fixture.startedPIDs().count == 1)
        #expect(fixture.command(["stop"]).code == 0)
        #expect(serve(fixture, "second").code == 0)
        #expect(try fixture.status().contextTokens == 16384)
        // Another model joins the server at its reduced context instead of taking the loaded one away.
        try FileManager.default.removeItem(at: fixture.home.appendingPathComponent("context-limit"))
        let starts = fixture.startedPIDs().count
        #expect(serve(fixture).code == 0)
        #expect(try fixture.status().contextTokens == 16384)
        // One that asks for more than the server holds is refused, and nothing is stopped.
        let more = serve(fixture, "fixture", ["--min-context", "20000"])
        #expect(more.code != 0 && more.output.contains("Stop it first"))
        #expect(fixture.startedPIDs().count == starts)
        #expect(try fixture.status().phase == .ready)
    }

    @Test func aChosenSizeAboveTheReducedContextLoadsTheFullOneAgain() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        try limit(10_000, in: fixture)
        #expect(serve(fixture).code == 0)
        #expect(try fixture.status().contextTokens == 8192)
        try FileManager.default.removeItem(at: fixture.home.appendingPathComponent("context-limit"))
        #expect(serve(fixture, "fixture", ["--min-context", "8000"]).code == 0)
        #expect(try fixture.status().contextTokens == 8192)
        #expect(serve(fixture, "fixture", ["--min-context", "20000"]).code == 0)
        #expect(try fixture.status().contextTokens == 32768)
    }
}

@Suite struct ModelContextRetryTests {
    @Test func aWatchdogStopAllowsOneMoreTryAndOnlyWhenItSavesEnough() {
        let next = { (stops: Int, saved: UInt64) in
            ModelRunner.nextContext(after: 32768, keeping: nil, stoppedByWatchdog: true, watchdogStops: stops) { _ in saved }
        }
        #expect(next(1, 512 << 20) == 16384)
        #expect(next(1, 511 << 20) == nil)
        #expect(next(2, 1 << 40) == nil)
        #expect(ModelRunner.nextContext(after: 32768, keeping: nil, stoppedByWatchdog: false, watchdogStops: 0) { _ in 0 } == 16384)
        #expect(ModelRunner.nextContext(after: 32768, keeping: 20_000, stoppedByWatchdog: false, watchdogStops: 0) { _ in 0 } == nil)
    }

    @Test func theLogSaysWhyALoadFailed() throws {
        let runner = ModelRunner(store: ModelStore(directory: try scratchDir("context-log")))
        var session = ModelRunner.Session(id: "s", model: "m", host: "127.0.0.1", port: 1, executable: "/x", backend: .llamaCPP)
        session.contextTokens = 16384
        try runner.save(session)
        func failure(_ log: String, _ backend: LocalModelBackend = .llamaCPP, after error: (any Error)? = nil) throws -> ModelContextFailure? {
            try Data(log.utf8).write(to: runner.log)
            return runner.contextFailure(session, backend: backend, after: error)
        }
        // From llama-server b13494 with a context no Mac could hold.
        let real = "0.10.977.630 E llama_init_from_model: failed to initialize the context: failed to allocate buffer for kv cache\n"
        #expect(try failure(real)?.window == 16384)
        #expect(try failure(real, .mlx) == nil)
        #expect(try failure("exiting due to model loading error\n") == nil)
        let stopped = "loading\n" + ModelMemoryWatchdog.message(model: "M") + "\n"
        #expect(try failure(stopped, after: CLIError("the connection closed"))?.stoppedByWatchdog == true)
        #expect(try failure(real, after: CLIError("out of memory for the weights")) == nil)
    }
}
