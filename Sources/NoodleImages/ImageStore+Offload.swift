import Foundation
import NoodleCore

/// One copy of each layer (ADR 0030): once the main VM can give back a layer's exact tar, its Mac blob is deleted.
extension ImageStore {
    /// The main VM confirmed these layers are exact. Blobs of the ones a catalog image uses and nothing pins go now;
    /// the rest go when an image starts using them or their pin drops.
    public func noteExact(_ digests: [String]) throws {
        exactInVM.formUnion(digests)
        try offloadReady()
    }

    /// The VM no longer has these layers (removed, or its disk was replaced).
    public func forgetExact(_ digests: [String]) { exactInVM.subtract(digests) }

    public func isVMOnly(_ digest: String) -> Bool {
        images.values.contains { $0.layers.contains { $0.digest == digest && $0.isVMOnly } }
    }

    /// The catalog records VM-only first, then the blob is deleted: a crash in between leaves a spare blob, never
    /// an image whose only copy is gone without the catalog knowing.
    func offloadReady() throws {
        guard !offloading, catalogError == nil else { return }
        offloading = true
        defer { offloading = false }
        var ready = Set<String>()
        // An image that still counts on the Mac blob keeps it, whatever another image recorded for the same layer.
        let needed = Set(images.values.flatMap { $0.layers.filter { !$0.isVMOnly }.map(\.digest) })
        for img in images.values {
            for l in img.layers where pinned[l.digest] == nil {
                // A blob restored for a reader goes again once its lease ends.
                if l.isVMOnly { if blobs.has(l.digest), !needed.contains(l.digest) { blobs.remove(l.digest) }; continue }
                if exactInVM.contains(l.digest), canRestore(l) { ready.insert(l.digest) }
            }
        }
        guard !ready.isEmpty else { return }
        var candidate = images
        for (id, var img) in candidate {
            var changed = false
            for i in img.layers.indices where ready.contains(img.layers[i].digest) { img.layers[i].vmOnly = true; changed = true }
            if changed { candidate[id] = img }
        }
        try persist(candidate)
        for d in ready { blobs.remove(d) }
    }

    /// Only layers whose blob can be made again leave the Mac: a plain tar is the VM's exact tar byte for byte, and a
    /// pulled layer can be downloaded again. A compressed layer made here (an OCI archive load) keeps its blob.
    func canRestore(_ l: LayerRef) -> Bool {
        l.guestMedia == "tar" ? l.digest == l.diffID : !sources(l).isEmpty
    }

    /// Puts the Mac blobs of an image's VM-only layers back for a reader that reads the blob store itself (scan, build
    /// bases, raw runs). They stay pinned for `lease`, then go again.
    public func restoreBlobs(_ imageID: String, lease: Duration = .seconds(600)) async throws {
        guard let img = images[imageID] else { throw ImageError.notFound(imageID) }
        let missing = img.layers.filter { $0.isVMOnly && !blobs.has($0.digest) }
        let held = img.layers.filter(\.isVMOnly).map(\.digest)
        pin(held)
        do { for l in missing { try await restoreBlob(l) } } catch { unpin(held); throw error }
        Task { [weak self] in
            try? await Task.sleep(for: lease)
            await self?.unpin(held)
        }
    }

    /// One VM-only layer's Mac blob, back as it was: the VM's exact tar for a plain-tar layer, else a fresh download.
    /// The caller pins it.
    public func restoreBlob(_ l: LayerRef) async throws {
        if blobs.has(l.digest) { return }
        if l.guestMedia == "tar", l.digest == l.diffID {
            let tar = try await vmTarFile(l)
            defer { try? FileManager.default.removeItem(at: tar) }
            if !blobs.has(l.digest) { try blobs.install(tar, as: l.digest) }
            return
        }
        try await refetch(l)
    }

    func restoreVMOnly(_ digest: String) async throws {
        if let l = images.values.lazy.flatMap(\.layers).first(where: { $0.digest == digest && $0.isVMOnly }) { try await restoreBlob(l) }
    }

    /// Downloads a VM-only layer's blob again from the repository it was pulled from, for a VM that lost the layer.
    /// A layer made here (built, committed, loaded) has no other copy, and the error says so.
    public func refetch(_ layer: LayerRef) async throws {
        if blobs.has(layer.digest) { return }
        let candidates = sources(layer)
        guard !candidates.isEmpty else {
            throw ImageError.notFound("layer \(Digest.short(layer.digest)) is missing from the Noodle VM and was made on this Mac, so there is no copy to fetch. Remove the image and build or load it again")
        }
        // A registry a layer came from may be gone (a throwaway local one); the same digest is often on another.
        var last: Error?
        for source in candidates {
            do {
                let ref = try ImageReference.parse(source + "@" + layer.digest)
                try await registry.fetchBlob(ref, digest: layer.digest, expectedSize: layer.size, into: blobs)
                return
            } catch { last = error }
        }
        throw last ?? ImageError.notFound(layer.digest)
    }

    /// Every repository the layer is known to come from: its recorded source, the sources other images recorded for
    /// it, and the repositories of their repo digests (images pulled before layers recorded a source).
    func sources(_ layer: LayerRef) -> [String] {
        var out: [String] = []
        func add(_ s: String?) { if let s, !out.contains(s) { out.append(s) } }
        add(layer.source)
        for img in images.values {
            guard let l = img.layers.first(where: { $0.digest == layer.digest }) else { continue }
            add(l.source)
            for rd in img.repoDigests {
                guard let at = rd.firstIndex(of: "@"), let ref = try? ImageReference.parse(String(rd[..<at])) else { continue }
                add(ref.name)
            }
        }
        return out
    }

    /// The exact tar of a VM-only layer as a temporary file the caller deletes.
    func vmTarFile(_ layer: LayerRef) async throws -> URL {
        guard let vmLayerTar else { throw ImageError.io("layer \(Digest.short(layer.digest)) is stored in the Noodle VM, which is not available") }
        return try await vmLayerTar(layer)
    }
}
