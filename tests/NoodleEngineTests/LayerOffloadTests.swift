import Foundation
import Testing
import NoodleCore
@testable import NoodleImages

/// ADR 0030: a layer's Mac blob goes only once the VM can give it back and the blob can be made again.
@Suite struct LayerOffloadTests {
    private func store() throws -> (ImageStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (ImageStore(paths: NoodlePaths(root: root)), root)
    }

    private func blob(_ s: ImageStore, _ text: String) throws -> (String, Int64) {
        let d = try s.blobs.put(Data(text.utf8))
        return (d, Int64(text.utf8.count))
    }

    @Test func offloadsOnlyRestorableExactUnpinnedLayers() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let (tarD, tarN) = try blob(s, "plain tar")
        let (pulledD, pulledN) = try blob(s, "pulled gzip")
        let (localGzD, localGzN) = try blob(s, "loaded gzip")
        let other = "sha256:" + String(repeating: "2", count: 64)
        let layers = [
            LayerRef(digest: tarD, diffID: tarD, mediaType: MediaType.ociLayerTar, size: tarN),
            LayerRef(digest: pulledD, diffID: other, mediaType: MediaType.dockerLayerGzip, size: pulledN, source: "docker.io/library/alpine"),
            LayerRef(digest: localGzD, diffID: other, mediaType: MediaType.dockerLayerGzip, size: localGzN),
        ]
        var cfg = ImageConfig(); cfg.created = "2026-01-01T00:00:00Z"
        let img = try await s.register(config: cfg, layers: layers, tags: ["t:1"])

        await s.pin([pulledD])
        try await s.noteExact([tarD, pulledD, localGzD])
        #expect(!s.blobs.has(tarD))
        #expect(s.blobs.has(pulledD))        // pinned: an unpack or push is still reading it
        #expect(s.blobs.has(localGzD))       // nothing could make it again
        await s.unpin([pulledD])
        #expect(!s.blobs.has(pulledD))

        let after = try #require(await s.get(id: img.id))
        #expect(after.layers.map(\.isVMOnly) == [true, true, false])

        // A blob put back for a reader goes again when its lease ends.
        let back = s.blobs.tempURL()
        try Data("pulled gzip".utf8).write(to: back)
        try s.blobs.install(back, as: pulledD)
        await s.pin([pulledD])
        #expect(s.blobs.has(pulledD))
        await s.unpin([pulledD])
        #expect(!s.blobs.has(pulledD))
    }

    /// An image made after a restart shares a layer with one that is already VM-only: its Mac blob stays until the
    /// VM confirms the layer again.
    @Test func aBlobAnotherImageStillNeedsIsKept() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let (d, n) = try blob(s, "shared tar")
        let layer = LayerRef(digest: d, diffID: d, mediaType: MediaType.ociLayerTar, size: n)
        var cfg = ImageConfig(); cfg.created = "2026-01-01T00:00:00Z"
        _ = try await s.register(config: cfg, layers: [layer], tags: ["a:1"])
        try await s.noteExact([d])
        #expect(!s.blobs.has(d))

        await s.forgetExact([d])
        _ = try s.blobs.put(Data("shared tar".utf8))
        cfg.created = "2026-01-02T00:00:00Z"
        let second = try await s.register(config: cfg, layers: [layer], tags: ["b:1"])
        try #require(await s.get(id: second.id)?.layers.first?.isVMOnly == false)
        await s.pin([d]); await s.unpin([d])
        #expect(s.blobs.has(d))
    }

    /// A layer shared by images from two registries can be fetched from either; the first may be gone.
    @Test func everyKnownSourceIsACandidate() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let (d, n) = try blob(s, "shared")
        let other = "sha256:" + String(repeating: "3", count: 64)
        var a = ImageConfig(); a.created = "2026-01-01T00:00:00Z"
        var b = ImageConfig(); b.created = "2026-02-01T00:00:00Z"
        _ = try await s.register(config: a, layers: [LayerRef(digest: d, diffID: other, mediaType: MediaType.dockerLayerGzip, size: n,
                                                              source: "127.0.0.1:5000/gone")])
        _ = try await s.register(config: b, layers: [LayerRef(digest: d, diffID: other, mediaType: MediaType.dockerLayerGzip, size: n,
                                                              source: "docker.io/library/alpine")])
        let srcs = await s.sources(LayerRef(digest: d, diffID: other, mediaType: MediaType.dockerLayerGzip, size: n))
        #expect(Set(srcs) == ["127.0.0.1:5000/gone", "docker.io/library/alpine"])
    }

    @Test func mountsOnlyFromAnotherRepositoryOnTheSameRegistry() throws {
        let ref = try ImageReference.parse("ghcr.io/me/app:1")
        #expect(ImageStore.sameRegistryPath("ghcr.io/other/base", as: ref) == "other/base")
        #expect(ImageStore.sameRegistryPath("ghcr.io/me/app", as: ref) == nil)
        #expect(ImageStore.sameRegistryPath("docker.io/library/alpine", as: ref) == nil)
        #expect(ImageStore.sameRegistryPath(nil, as: ref) == nil)
    }
}
