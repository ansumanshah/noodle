import Foundation
import NoodleCore
import Testing
@testable import NoodleEngine
@testable import NoodleImages

/// Intel and ARM under one tag.
@Suite struct ImagePlatformsTests {
    private func store() -> (ImageStore, URL) {
        let root = testFolder.appendingPathComponent(UUID().uuidString)
        return (ImageStore(paths: NoodlePaths(root: root)), root)
    }

    private func config(_ architecture: String, _ created: String = "2026-01-01T00:00:00Z") -> ImageConfig {
        var c = ImageConfig(); c.os = "linux"; c.architecture = architecture; c.created = created
        return c
    }

    /// Loads what a build for `architectures` hands over.
    private func build(_ store: ImageStore, _ root: URL, _ architectures: [String], tag: String, created: String = "2026-01-01T00:00:00Z") async throws -> [LocalImage] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent(UUID().uuidString)
        let writer = try TarWriter(url: archive)
        var manifest: [[String: Any]] = [], digests = Set<String>()
        for a in architectures {
            let data = try JSONEncoder().encode(config(a, created))
            digests.insert(Digest.sha256(data))
            try writer.addFile(a + ".json", data: data)
            manifest.append(["Config": a + ".json", "RepoTags": [String](), "Layers": [String]()])
        }
        try writer.addFile("manifest.json", data: JSONSerialization.data(withJSONObject: manifest))
        try writer.finish()
        return try await store.load(from: archive, buildTags: [tag], expectedBuildConfigs: digests)
    }

    @Test func aBuildForTwoPlatformsKeepsBothAndTheMacsOwnComesFirst() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await build(store, root, ["amd64", "arm64"], tag: "app:1")
        #expect(await store.named("app:1").map(\.architecture) == ["arm64", "amd64"])
        #expect(try await store.resolve("app:1").architecture == "arm64")
        #expect(try await store.resolve("app:1", platform: .amd64).architecture == "amd64")
    }

    @Test func aPlainBuildTakesTheTagFromEveryPlatform() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await build(store, root, ["amd64", "arm64"], tag: "app:1")
        let new = try await build(store, root, ["amd64"], tag: "app:1", created: "2026-02-01T00:00:00Z")
        #expect(await store.named("app:1").map(\.id) == new.map(\.id))
    }

    @Test func aCopyOfATagHoldsBothAndAnIDTagsOne() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        let built = try await build(store, root, ["amd64", "arm64"], tag: "app:1")
        _ = try await store.tag("app:1", as: "copy:1")
        #expect(await store.named("copy:1").count == 2)
        let intel = try #require(built.first { $0.architecture == "amd64" })
        _ = try await store.tag(intel.id, as: "copy:1")
        #expect(await store.named("copy:1").map(\.id) == [intel.id])
        #expect(await store.named("app:1").count == 2)
    }

    @Test func removingATagRemovesBothOrNeither() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        let built = try await build(store, root, ["amd64", "arm64"], tag: "app:1")
        let intel = try #require(built.first { $0.architecture == "amd64" })
        await #expect(throws: ImageError.self) { try await store.remove("app:1", inUse: { $0 == intel.id }) }
        #expect(await store.named("app:1").count == 2)
        let removed = try await store.remove("app:1")
        #expect(removed.filter { $0.kind == .untagged }.map(\.value) == ["app:1"])
        #expect(await store.all().isEmpty)
    }

    /// Two pulls share a tag only while the registry serves the same index: a newer one leaves no old platform behind.
    @Test func aTagIsSharedOnlyWithinOneIndex() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        let intel = try await store.register(config: config("amd64"), layers: [], tags: ["app:1"])
        await store.markPulled(intel.id, repoDigest: "app@sha256:one")
        var arm = try await store.register(config: config("arm64"), layers: [])
        await store.markPulled(arm.id, repoDigest: "app@sha256:one")
        var images = Dictionary(uniqueKeysWithValues: await store.all().map { ($0.id, $0) })
        ImageStore.setPulledTag(&images, "app:1", on: &arm, from: "app@sha256:one", takingTag: true)
        #expect(images[intel.id]?.repoTags == ["app:1"])
        ImageStore.setPulledTag(&images, "app:1", on: &arm, from: "app@sha256:two", takingTag: true)
        #expect(images[intel.id]?.repoTags == [])
    }

    /// `FROM app:1` for Intel must not leave `docker run app:1` running Intel.
    @Test func aBasePulledForABuildLeavesTheTagWhereItWas() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        let arm = try await store.register(config: config("arm64"), layers: [], tags: ["app:1"])
        var intel = try await store.register(config: config("amd64"), layers: [])
        var images = Dictionary(uniqueKeysWithValues: await store.all().map { ($0.id, $0) })
        ImageStore.setPulledTag(&images, "app:1", on: &intel, from: "app@sha256:new", takingTag: false)
        #expect(images[arm.id]?.repoTags == ["app:1"])
        #expect(intel.repoTags.isEmpty)
        ImageStore.setPulledTag(&images, "other:1", on: &intel, from: "app@sha256:new", takingTag: false)
        #expect(intel.repoTags == ["other:1"])
    }

    @Test func removingOnePlatformLeavesTheOther() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await build(store, root, ["amd64", "arm64"], tag: "app:1")
        await #expect(throws: ImageError.self) { try await store.remove("app:1", platforms: [Platform(os: "linux", architecture: "s390x")]) }
        _ = try await store.remove("app:1", platforms: [.amd64])
        #expect(await store.all().map(\.architecture) == ["arm64"])
        #expect(await store.named("app:1").count == 1)
    }

    @Test func aTagIsOneLineInTheListAndNamesItsPlatformsWhenAsked() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try paths.ensureDirectories()
        _ = try await build(engine.imageStore, paths.root, ["amd64", "arm64"], tag: "app:1")
        let line = await engine.listImages(manifests: true)
        #expect(line.map(\.RepoTags) == [["app:1"]])
        #expect(line.first?.Manifests?.map(\.ImageData.Platform.architecture) == ["arm64", "amd64"])
        #expect(await engine.listImages(all: true).count == 2)
        #expect(try await engine.inspectImage("app:1", manifests: true).Manifests?.count == 2)
        #expect(try await engine.inspectImage("app:1").Manifests == nil)
    }

    @Test func tagsThatHoldDifferentPlatformsAreLinesOfTheirOwn() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try paths.ensureDirectories()
        let built = try await build(engine.imageStore, paths.root, ["amd64", "arm64"], tag: "app:1")
        let arm = try #require(built.first { $0.architecture == "arm64" })
        _ = try await engine.imageStore.tag("app:1", as: "app:both")
        _ = try await engine.imageStore.tag(arm.id, as: "app:arm")
        let lines = await engine.listImages(manifests: true)
        #expect(Set(lines.map(\.RepoTags)) == [["app:1", "app:both"], ["app:arm"]])
        #expect(lines.first { $0.RepoTags == ["app:arm"] }?.Manifests?.map(\.ID) == [arm.id])
        #expect(lines.allSatisfy { $0.Id == arm.id })
    }

    @Test func aReferencePatternNamesATagOrARepository() {
        var filter = ImageListFilter()
        filter.references = ["localhost:5000/app", "base:1"]
        #expect(filter.matchesReference("localhost:5000/app:2"))
        #expect(filter.matchesReference("base:1"))
        #expect(!filter.matchesReference("base:2"))
        #expect(!filter.matchesReference("localhost:5000/other:1"))
        #expect(ImageListFilter.repository("localhost:5000/app@sha256:aa") == "localhost:5000/app")
    }

    @Test func aBaseForAnotherPlatformIsNotUsedInItsPlace() async throws {
        let (store, root) = store(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await store.register(config: config("arm64"), layers: [], tags: ["base:1"])
        let ref = try ImageReference.parse("base:1")
        #expect(await store.buildBase(matching: ref)?.architecture == "arm64")
        #expect(await store.buildBase(matching: ref, platform: .amd64) == nil)
    }

    /// `FROM name` when only the Intel version exists anywhere: it is used, not reported as missing.
    @Test func aLocalBaseThatExistsForOnePlatformOnlyIsStillUsed() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try paths.ensureDirectories()
        let image = try await engine.imageStore.register(config: config("amd64"), layers: [], tags: ["registry.invalid/only-intel:1"])
        let base = try await engine.resolveBuildBase("registry.invalid/only-intel:1", pull: false, preferLocal: true)
        #expect(base?.blobs.contains(image.id) == true)
    }

    /// A pull that fails must not put ARM files into an image labelled Intel.
    @Test func aPulledBaseForAnotherPlatformIsNoStandInWhenThePullFails() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try paths.ensureDirectories()
        let image = try await engine.imageStore.register(config: config("arm64"), layers: [], tags: ["registry.invalid/base:1"])
        await engine.imageStore.markPulled(image.id, repoDigest: "registry.invalid/base@sha256:" + String(repeating: "a", count: 64))
        await #expect(throws: EngineError.self) {
            try await engine.resolveBuildBase("registry.invalid/base:1", pull: false, preferLocal: true, platform: .amd64)
        }
    }
}

@Suite struct PullErrorTests {
    @Test func aMistypedImageReadsLikeDocker() {
        for refused in [ImageError.denied("token endpoint returned 403"), .notFound("manifest")] {
            #expect("\(Engine.pullError(refused, ref: "nosuch:1"))".contains("repository does not exist or may require 'docker login'"))
        }
        #expect("\(Engine.pullError(.unauthorized("credentials require HTTPS"), ref: "x"))".contains("credentials require HTTPS"))
    }
}
