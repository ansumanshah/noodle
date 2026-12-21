import Foundation
import Testing
import NoodleCore
@testable import NoodleImages

/// Images pulled before ADR 0030 get their single copy lazily, and an unchanged pulled image pushes its own manifest.
@Suite struct LayerMigrationTests {
    private func store() throws -> (ImageStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (ImageStore(paths: NoodlePaths(root: root)), root)
    }

    @Test func candidatesAreRestorableLayersWithABlobTriedOnce() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let pulled = try s.blobs.put(Data("pulled gzip".utf8))
        let loaded = try s.blobs.put(Data("loaded gzip".utf8))
        let exact = try s.blobs.put(Data("exact tar".utf8))
        let gone = "sha256:" + String(repeating: "4", count: 64)
        let diff = "sha256:" + String(repeating: "2", count: 64)
        var cfg = ImageConfig(); cfg.created = "2026-01-01T00:00:00Z"
        _ = try await s.register(config: cfg, layers: [
            LayerRef(digest: pulled, diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 11, source: "docker.io/library/alpine"),
            LayerRef(digest: loaded, diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 11),   // no other copy: kept
            LayerRef(digest: exact, diffID: exact, mediaType: MediaType.ociLayerTar, size: 9),
            LayerRef(digest: gone, diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 3, source: "docker.io/library/alpine"),
        ], tags: ["old:1"])
        // A second image sharing the pulled layer lists it once.
        var cfg2 = ImageConfig(); cfg2.created = "2026-02-01T00:00:00Z"
        _ = try await s.register(config: cfg2, layers: [
            LayerRef(digest: pulled, diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 11, source: "docker.io/library/alpine")])

        #expect(Set(await s.migrationCandidates().map(\.digest)) == [pulled, exact])
        await s.markMigrationTried([exact])
        #expect(await s.migrationCandidates().map(\.digest) == [pulled])
        // Tried is kept across daemon starts.
        #expect(await ImageStore(paths: NoodlePaths(root: root)).migrationCandidates().map(\.digest) == [pulled])
        // Once the VM reports it exact the blob goes through the usual path, and it is no longer a candidate.
        try await s.noteExact([pulled])
        #expect(!s.blobs.has(pulled))
        #expect(await s.migrationCandidates().isEmpty)
        #expect(s.blobs.has(loaded))
    }

    /// The lead's rule: a pulled layer's blob may go only while a registry it came from still serves it.
    @Test func onlyLayersARegistryStillServesMayLoseTheirBlob() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let diff = "sha256:" + String(repeating: "2", count: 64)
        let served = LayerRef(digest: try s.blobs.put(Data("a".utf8)), diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 1,
                              source: "ghcr.io/me/up")
        let gone = LayerRef(digest: try s.blobs.put(Data("b".utf8)), diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 1,
                            source: "127.0.0.1:5000/cleaned")
        let tarD = try s.blobs.put(Data("c".utf8))
        let tar = LayerRef(digest: tarD, diffID: tarD, mediaType: MediaType.ociLayerTar, size: 1)
        var cfg = ImageConfig(); cfg.created = "2026-01-01T00:00:00Z"
        _ = try await s.register(config: cfg, layers: [served, gone, tar])
        let asked = Calls()
        let ok = await s.migrationServable([served, gone, tar]) { source, _ in
            await asked.add(source)
            return source == "ghcr.io/me/up"   // the other registry is unreachable or lost the blob
        }
        #expect(ok.map(\.digest) == [served.digest, tar.digest])
        #expect(await asked.all == ["ghcr.io/me/up", "127.0.0.1:5000/cleaned"])   // a plain tar needs no registry
        #expect(!(await s.migrationCandidates().map(\.digest)).contains(gone.digest))   // kept for good, not asked again
        #expect(s.blobs.has(gone.digest))
    }

    /// A failing layer is marked tried and the loop goes on; only a VM that went away stops it, leaving the rest untried.
    /// A layer whose image was removed meanwhile is never sent.
    @Test func migrateSkipsFailuresAndRemovedLayersAndStopsOnlyWhenTheVMGoes() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let diff = "sha256:" + String(repeating: "2", count: 64)
        func layer(_ text: String) throws -> LayerRef {
            LayerRef(digest: try s.blobs.put(Data(text.utf8)), diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 1, source: "docker.io/x/y")
        }
        let bad = try layer("bad"), good = try layer("good"), later = try layer("later")
        let removed = LayerRef(digest: "sha256:" + String(repeating: "7", count: 64), diffID: diff, mediaType: MediaType.dockerLayerGzip, size: 1)
        var cfg = ImageConfig(); cfg.created = "2026-01-01T00:00:00Z"
        _ = try await s.register(config: cfg, layers: [bad, good, later])
        struct DiskFull: Error {}

        let sent = Calls()
        let done = await s.migrate([bad, removed, good], unpack: { l in
            await sent.add(l.digest)
            if l.digest == bad.digest { throw DiskFull() }
        }, vmGone: { false })
        #expect(done == 1)
        #expect(await sent.all == [bad.digest, good.digest])
        #expect(await s.migrationCandidates().map(\.digest) == [later.digest])   // bad is not streamed again at the next wake

        let gone = await s.migrate([later], unpack: { _ in throw DiskFull() }, vmGone: { true })
        #expect(gone == 0)
        #expect(await s.migrationCandidates().map(\.digest) == [later.digest])   // the VM stopped: try again next boot
    }

    @Test func pushReusesTheOriginalManifestOnlyWhenNothingChanged() async throws {
        let (s, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let cfgID = try s.blobs.put(Data("{}".utf8))
        let layer = Descriptor(mediaType: "application/vnd.oci.image.layer.v1.tar+gzip", digest: "sha256:" + String(repeating: "5", count: 64), size: 7)
        // Not this encoder's formatting: only the stored bytes give back the same digest.
        let original = Data("""
        {"schemaVersion":2,"mediaType":"\(MediaType.ociManifest)",
         "config":{"mediaType":"application/vnd.oci.image.config.v1+json","digest":"\(cfgID)","size":2},
         "layers":[{"mediaType":"\(layer.mediaType)","digest":"\(layer.digest)","size":7}]}
        """.utf8)
        let mdigest = try s.blobs.put(original)
        var cfg = ImageConfig(); cfg.created = "2026-01-01T00:00:00Z"
        let img = LocalImage(id: cfgID, manifestDigest: mdigest, repoTags: [], repoDigests: [], config: cfg,
                             layers: [LayerRef(digest: layer.digest, diffID: layer.digest, mediaType: layer.mediaType, size: 7)],
                             created: Date(), os: "linux", architecture: "arm64", variant: nil, parent: "", comment: "")

        let reused = try #require(await s.originalManifest(img, layers: [layer]))
        #expect(reused.0 == original)
        #expect(reused.1 == MediaType.ociManifest)
        // A layer pushed under a new digest (made again from the VM tar) means a new manifest.
        var other = layer; other.digest = "sha256:" + String(repeating: "6", count: 64)
        #expect(await s.originalManifest(img, layers: [other]) == nil)
        var built = img; built.manifestDigest = nil
        #expect(await s.originalManifest(built, layers: [layer]) == nil)
    }
}

private actor Calls {
    var all: [String] = []
    func add(_ s: String) { all.append(s) }
}
