import Foundation
@testable import NoodleEngine
import NoodleImages
import Testing

@Suite("DockerModelRunnerWording")
struct DockerModelRunnerWordingTests {
    /// `docker model list` said "57 years ago" for every model.
    @Test func modelsCarryTheDayTheyCameToThisMac() throws {
        let home = testFolder.appendingPathComponent("noodle-dmr-dates-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let weights = home.appendingPathComponent("models/weights")
        try FileManager.default.createDirectory(at: weights.appendingPathComponent("folder.mlx"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: weights.appendingPathComponent("file.gguf"))
        let added = DockerModelRunner.added(["folder", "file", "gone"], home: home)
        let now = Int64(Date().timeIntervalSince1970)
        #expect(Set(added.keys) == ["folder", "file"] && added.values.allSatisfy { abs($0 - now) < 120 })
    }

    @Test func aModelThatDoesNotExistIsNotFoundAndNotASignInProblem() throws {
        for error in [ImageError.denied("ai/not-there"), .notFound("ai/not-there")] {
            let told = try #require(DockerModelRunner.pullError(error, ref: "ai/not-there") as? DockerModelRunnerError)
            #expect(told.status == 404 && told.description.contains("no public model named ai/not-there"))
        }
        #expect(DockerModelRunner.pullError(CancellationError(), ref: "x") is CancellationError)
    }
}
