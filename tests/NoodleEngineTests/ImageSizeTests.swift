import Foundation
import Testing
import NoodleCore
@testable import NoodleImages

@Suite struct ImageSizeTests {
    /// A gzip layer reports its uncompressed size before and after the guest unpacks it, for every image sharing it.
    @Test func sizeDoesNotDependOnUnpackState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImageStore(paths: NoodlePaths(root: root))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let plain = root.appendingPathComponent("plain"), gz = root.appendingPathComponent("plain.gz")
        try Data(repeating: 0, count: 500_000).write(to: plain)
        _ = try Gzip.compress(plain, to: gz)
        let digest = try Digest.sha256(file: gz)
        try store.blobs.install(gz, as: digest)
        let size = try #require((try FileManager.default.attributesOfItem(atPath: store.blobs.url(digest).path)[.size] as? NSNumber)?.int64Value)
        #expect(size < 500_000)
        let layer = LayerRef(digest: digest, diffID: "sha256:" + String(repeating: "1", count: 64), mediaType: MediaType.dockerLayerGzip, size: size)
        var a = ImageConfig(); a.created = "2026-01-01T00:00:00Z"
        var b = ImageConfig(); b.created = "2026-02-01T00:00:00Z"
        let first = try await store.register(config: a, layers: [layer], tags: ["a:1"])
        let second = try await store.register(config: b, layers: [layer], tags: ["b:1"])
        #expect(first.size == 500_000 && second.size == 500_000)
        await store.setUnpackedBytes(layerDigest: digest, bytes: 500_000)
        #expect(await store.get(id: second.id)?.size == 500_000)
    }

    /// A trailer that cannot be the real size (2-member gzip footer, size wrapped past 4 GiB) leaves the size unknown.
    @Test func implausibleGzipTrailerIsIgnored() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImageStore(paths: NoodlePaths(root: root))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let plain = root.appendingPathComponent("plain"), gz = root.appendingPathComponent("plain.gz")
        try Data(repeating: 0, count: 500_000).write(to: plain)
        _ = try Gzip.compress(plain, to: gz)
        let one = try Data(contentsOf: gz)
        let tiny = root.appendingPathComponent("tiny"), tinyGz = root.appendingPathComponent("tiny.gz")
        try Data("footer".utf8).write(to: tiny)
        _ = try Gzip.compress(tiny, to: tinyGz)
        var wrapped = one
        wrapped.replaceSubrange((wrapped.count - 4)..., with: [16, 0, 0, 0])
        for (i, blob) in [one + (try Data(contentsOf: tinyGz)), wrapped].enumerated() {
            let digest = try store.blobs.put(blob)
            let layer = LayerRef(digest: digest, diffID: digest, mediaType: MediaType.dockerLayerGzip, size: Int64(blob.count))
            var cfg = ImageConfig(); cfg.created = "2026-01-0\(i + 1)T00:00:00Z"
            let img = try await store.register(config: cfg, layers: [layer], tags: ["x:\(i)"])
            #expect(img.layers[0].unpackedBytes == nil)
            #expect(img.size == Int64(blob.count))
        }
    }
}
