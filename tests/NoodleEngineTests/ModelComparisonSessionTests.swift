import Foundation
import Testing

@Suite(.tags(.slow), .enabled(if: RunnerFixture.canBindLoopback, "Requires permission to bind a loopback listener"))
struct ModelComparisonSessionTests {
    @Test func compareLeavesAnExistingServerAndAReplacementAlone() throws {
        let fixture = try RunnerFixture()
        defer { fixture.cleanUp() }
        let result = fixture.command(["serve", "fixture", "--port", String(fixture.port)])
        try #require(result.code == 0, Comment(rawValue: result.output))
        let previous = try fixture.supervisorPID()
        let start = fixture.command(["_compare-start", "fixture"])
        #expect(start.code != 0 && start.output.contains("Stop the running model"))
        let stop = fixture.command(["_compare-stop", "fixture", UUID().uuidString])
        #expect(stop.code == 0)
        #expect(try fixture.supervisorPID() == previous)
        #expect(try fixture.status().phase == .ready)
    }
}
