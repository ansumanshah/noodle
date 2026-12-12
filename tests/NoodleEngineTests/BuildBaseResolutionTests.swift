import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleImages

extension ImageStore {
    /// What `docker pull` leaves on an image: a digest in its repository.
    func markPulled(_ id: String, repoDigest: String) { images[id]?.repoDigests.append(repoDigest) }
}

@Suite struct BuildBaseResolutionTests {
    private func engineWithBase() async throws -> (Engine, NoodlePaths, LocalImage) {
        let paths = tempPaths()
        let engine = Engine(paths: paths)
        try paths.ensureDirectories()
        let tar = paths.root.appendingPathComponent("rootfs.tar")
        let writer = try TarWriter(url: tar)
        try writer.addFile("hello", data: Data("world".utf8))
        try writer.finish()
        let image = try await engine.importImage(from: tar, repo: "base:1")
        await engine.imageStore.markPulled(image.id, repoDigest: "docker.io/library/base@sha256:" + String(repeating: "a", count: 64))
        return (engine, paths, image)
    }

    /// A base the registry also holds used to go back to the builder, which asked the registry on every build.
    @Test func aPulledBaseResolvesFromTheStoreWithoutAskingTheRegistry() async throws {
        let (engine, paths, image) = try await engineWithBase(); defer { try? FileManager.default.removeItem(at: paths.root) }
        #expect(try await engine.resolveBuildBase("base:1", pull: false) == nil)
        let base = try await engine.resolveBuildBase("base:1", pull: false, preferLocal: true)
        #expect(base?.blobs.contains(image.id) == true)
    }

    @Test func pullForcesTheRegistryEvenForALocalBase() async throws {
        let (engine, paths, _) = try await engineWithBase(); defer { try? FileManager.default.removeItem(at: paths.root) }
        #expect(try await engine.resolveBuildBase("base:1", pull: true, preferLocal: true) == nil)
    }

    /// The Mac pulls a missing public base itself; when it cannot (no such digest), the builder reports the error.
    @Test func aBaseTheMacCannotPullIsLeftToTheBuilder() async throws {
        let (engine, paths, _) = try await engineWithBase(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let ref = "registry.invalid/none@sha256:" + String(repeating: "b", count: 64)
        #expect(try await engine.resolveBuildBase(ref, pull: false, preferLocal: true) == nil)
    }
}
