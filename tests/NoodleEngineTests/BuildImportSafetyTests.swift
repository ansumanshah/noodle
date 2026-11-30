import Foundation
import Testing
import NoodleCore
@testable import NoodleImages

@Suite struct BuildImportSafetyTests {
    @Test func builderVerifiesConfigAndUsesOnlyRequestedTags() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImageStore(paths: NoodlePaths(root: root))
        var old = ImageConfig(); old.created = "2026-01-01T00:00:00Z"
        let existing = try await store.register(config: old, layers: [], tags: ["keep:latest", "target:latest"])
        var incoming = ImageConfig(); incoming.created = "2026-02-01T00:00:00Z"
        let config = try JSONEncoder().encode(incoming)
        let digest = Digest.sha256(config)
        let archive = root.appendingPathComponent("build.tar")
        let writer = try TarWriter(url: archive)
        try writer.addFile("config.json", data: config)
        let manifest: [[String: Any]] = [["Config": "config.json", "RepoTags": ["keep:latest", "evil:latest"], "Layers": [String]()]]
        try writer.addFile("manifest.json", data: JSONSerialization.data(withJSONObject: manifest))
        try writer.finish()
        let gz = root.appendingPathComponent("build.tar.gz")
        _ = try Gzip.compress(archive, to: gz)
        for invalid in [String(digest.dropFirst(7)), digest.uppercased(), "sha256:short"] {
            await #expect(throws: (any Error).self) { _ = try await store.load(from: archive, buildTags: ["target:latest"], expectedBuildConfig: invalid) }
        }
        await #expect(throws: (any Error).self) { _ = try await store.load(from: archive, buildTags: ["target:latest"], expectedBuildConfig: Digest.sha256(Data("wrong".utf8))) }
        await #expect(throws: (any Error).self) { _ = try await store.load(from: gz, buildTags: ["target:latest"], expectedBuildConfig: digest) }
        await #expect(throws: (any Error).self) { _ = try await store.load(from: archive, expectedBuildConfig: digest) }
        for (name, entries) in [("empty", [[String: Any]]()), ("multiple", manifest + manifest)] {
            let badArchive = root.appendingPathComponent("\(name).tar")
            let badWriter = try TarWriter(url: badArchive)
            try badWriter.addFile("manifest.json", data: JSONSerialization.data(withJSONObject: entries))
            try badWriter.finish()
            await #expect(throws: (any Error).self) { _ = try await store.load(from: badArchive, buildTags: [], expectedBuildConfig: digest) }
        }
        #expect(try await store.resolve("target:latest").id == existing.id)
        #expect(try await store.resolve("keep:latest").id == existing.id)
        #expect(await store.all().count == 1)
        let loaded = try await store.load(from: archive, buildTags: ["target:latest"], expectedBuildConfig: digest)
        #expect(loaded.first?.id == digest)
        #expect(try await store.resolve("target:latest").id == digest)
        #expect(try await store.resolve("keep:latest").id == existing.id)
        await #expect(throws: ImageError.self) { _ = try await store.resolve("evil:latest") }
        _ = try await store.load(from: archive, buildTags: [], expectedBuildConfig: digest)
        await #expect(throws: ImageError.self) { _ = try await store.resolve("evil:latest") }
        let restored = ImageStore(paths: NoodlePaths(root: root))
        #expect(try await restored.resolve("target:latest").id == digest)
        #expect(try await restored.resolve("keep:latest").id == existing.id)
    }

    @Test func reusableBaseLayerIsTakenFromTheStoreNotTheArchive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImageStore(paths: NoodlePaths(root: root))
        let base = Data(repeating: 7, count: 4096)
        let baseDigest = try store.blobs.put(base)
        var cfg = ImageConfig()
        cfg.rootfs = .init(type: "layers", diffIDs: [Digest.sha256(Data("diff".utf8))])
        let layer = "blobs/sha256/" + baseDigest.dropFirst(7)
        func archive(_ created: String) throws -> (URL, String) {
            var c = cfg; c.created = created
            let config = try JSONEncoder().encode(c)
            let url = root.appendingPathComponent(created + ".tar")
            let writer = try TarWriter(url: url)
            try writer.addFile(layer, data: Data(repeating: 9, count: 4096))   // same size, other bytes
            try writer.addFile("config.json", data: config)
            let manifest: [[String: Any]] = [["Config": "config.json", "Layers": [layer]]]
            try writer.addFile("manifest.json", data: JSONSerialization.data(withJSONObject: manifest))
            try writer.finish()
            return (url, Digest.sha256(config))
        }
        let (first, firstConfig) = try archive("2026-01-01T00:00:00Z")
        let reused = try await store.load(from: first, buildTags: ["r:1"], expectedBuildConfig: firstConfig, reusableBlobs: [baseDigest])
        #expect(reused.first?.layers.map(\.digest) == [baseDigest])
        #expect(try Data(contentsOf: store.blobs.url(baseDigest)) == base)
        // Named but absent, as the native builder's export leaves a base layer: only a reusable digest is accepted.
        let absent = root.appendingPathComponent("absent.tar")
        var c3 = cfg; c3.created = "2026-01-03T00:00:00Z"
        let config3 = try JSONEncoder().encode(c3)
        let w3 = try TarWriter(url: absent)
        try w3.addFile("config.json", data: config3)
        try w3.addFile("manifest.json", data: JSONSerialization.data(withJSONObject: [["Config": "config.json", "Layers": [layer]]]))
        try w3.finish()
        await #expect(throws: (any Error).self) { _ = try await store.load(from: absent, buildTags: ["r:3"], expectedBuildConfig: Digest.sha256(config3)) }
        let filled = try await store.load(from: absent, buildTags: ["r:3"], expectedBuildConfig: Digest.sha256(config3), reusableBlobs: [baseDigest])
        #expect(filled.first?.layers.map(\.digest) == [baseDigest])
        // Not offered for reuse: the archive's own bytes are hashed and stored as before.
        let (second, secondConfig) = try archive("2026-01-02T00:00:00Z")
        let copied = try await store.load(from: second, buildTags: ["r:2"], expectedBuildConfig: secondConfig)
        #expect(copied.first?.layers.map(\.digest) == [Digest.sha256(Data(repeating: 9, count: 4096))])
    }
}
