import Foundation
import NoodleCore

extension ImageStore {
    // MARK: push

    /// The repository path of `source` when it is on `ref`'s registry, which is the only place a mount can come from.
    static func sameRegistryPath(_ source: String?, as ref: ImageReference) -> String? {
        guard let source, let s = try? ImageReference.parse(source), s.registryHost == ref.registryHost, s.path != ref.path else { return nil }
        return s.path
    }

    public func push(_ reference: String, credential: RegistryCredential? = nil, progress: @escaping ProgressHandler) async throws -> String {
        let ref = try ImageReference.parse(reference)
        guard let tag = ref.tag ?? Optional(ref.digest) ?? nil else { throw ImageError.invalid("no tag") }
        let img = try resolve(ref.tag != nil ? ref.familiar : reference)
        try validateCatalog()
        progress(ProgressEvent(status: "The push refers to repository [\(ref.name)]"))

        // Layers: gzip anything stored as plain tar.
        var descriptors: [Descriptor] = []
        for layer in img.layers {
            descriptors.append(try await pushLayer(layer, to: ref, credential: credential, progress: progress))
        }
        // Config + manifest
        let cfgData = try blobs.read(img.id)
        if try await !registry.blobExists(ref, digest: img.id, credential: credential) {
            let tmp = blobs.tempURL()
            try cfgData.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await registry.pushBlob(ref, digest: img.id, file: tmp, credential: credential)
        }
        struct Out: Encodable {
            var schemaVersion = 2
            var mediaType = MediaType.dockerManifest
            var config: Descriptor
            var layers: [Descriptor]
        }
        let manifestData: Data, manifestType: String
        if let original = originalManifest(img, layers: descriptors) {
            (manifestData, manifestType) = original
        } else {
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            manifestData = try enc.encode(Out(config: Descriptor(mediaType: MediaType.dockerConfig, digest: img.id, size: Int64(cfgData.count)), layers: descriptors))
            manifestType = MediaType.dockerManifest
        }
        let digest = try await registry.pushManifest(ref, reference: tag, data: manifestData, mediaType: manifestType, credential: credential)
        progress(ProgressEvent(status: "\(tag): digest: \(digest) size: \(manifestData.count)"))
        // Keep the pushed manifest, so a build pinned to `name@digest` finds it here (prune keeps repo digests' blobs).
        _ = try? blobs.put(manifestData)
        // The catalog may have changed during the upload: the digest goes on the image as it is now, if it still exists.
        guard var updated = images[img.id] else { return digest }
        var images = images
        let rd = ref.familiarName + "@" + digest
        if !updated.repoDigests.contains(rd) { updated.repoDigests.append(rd) }
        images[img.id] = updated
        try persist(images)
        return digest
    }

    /// The manifest the image was pulled with, when it still names exactly this config and these layer blobs. Pushing
    /// those bytes keeps the manifest digest, so an unchanged pulled image keeps its repo digest.
    func originalManifest(_ img: LocalImage, layers: [Descriptor]) -> (Data, String)? {
        guard let d = img.manifestDigest, blobs.has(d), let data = try? blobs.read(d),
              let m = try? JSONDecoder().decode(Manifest.self, from: data), m.manifests == nil, m.config?.digest == img.id,
              m.layers?.map(\.digest) == layers.map(\.digest), m.layers?.map(\.mediaType) == layers.map(\.mediaType) else { return nil }
        return (data, m.mediaType ?? MediaType.ociManifest)
    }

    /// Uploads one layer (or finds the registry already has it) and returns the descriptor the manifest refers to it by.
    private func pushLayer(_ layer: LayerRef, to ref: ImageReference, credential: RegistryCredential?,
                           progress: @escaping ProgressHandler) async throws -> Descriptor {
        let short = Digest.short(layer.digest)
        // A layer only the VM holds (ADR 0030): the registry may already have it, or another repository on it may.
        // Only when neither does is the blob made again: downloaded, or for a plain tar taken from the VM.
        pin([layer.digest])
        defer { unpin([layer.digest]) }
        var vmTar: URL?
        if layer.isVMOnly, !blobs.has(layer.digest) {
            if layer.guestMedia != "tar" {
                let desc = Descriptor(mediaType: layer.mediaType == MediaType.ociLayerTar ? MediaType.dockerLayerGzip : layer.mediaType,
                                      digest: layer.digest, size: layer.size)
                if try await registry.blobExists(ref, digest: layer.digest, credential: credential) {
                    progress(ProgressEvent(id: short, status: "Layer already exists"))
                    return desc
                }
                var mounted: String?
                for from in sources(layer).compactMap({ Self.sameRegistryPath($0, as: ref) }) {
                    guard (try? await registry.mountBlob(ref, digest: layer.digest, from: from, credential: credential)) == true else { continue }
                    mounted = from
                    break
                }
                if let mounted {
                    progress(ProgressEvent(id: short, status: "Mounted from \(mounted)"))
                    return desc
                }
            }
            do { try await restoreBlob(layer) } catch where layer.guestMedia != "tar" {
                // No registry still has it: compress the VM's exact tar, which gets a new compressed digest.
                vmTar = try await vmTarFile(layer)
            }
        }
        defer { if let vmTar { try? FileManager.default.removeItem(at: vmTar) } }
        var digest = layer.digest, size = layer.size, media = layer.mediaType
        var uploadFile = vmTar ?? blobs.url(layer.digest)
        var tmp: URL?
        if layer.guestMedia == "tar" || vmTar != nil {
            let gz = blobs.tempURL()
            let r = try Gzip.compress(uploadFile, to: gz)
            digest = r.outputDigest; size = r.outputSize; media = MediaType.dockerLayerGzip
            uploadFile = gz; tmp = gz
        } else if media == MediaType.ociLayerZstd {
            media = MediaType.ociLayerZstd
        }
        defer { if let tmp { try? FileManager.default.removeItem(at: tmp) } }
        if try await registry.blobExists(ref, digest: digest, credential: credential) {
            progress(ProgressEvent(id: short, status: "Layer already exists"))
        } else {
            progress(ProgressEvent(id: short, status: "Preparing"))
            let throttle = Throttle()
            try await registry.pushBlob(ref, digest: digest, file: uploadFile, credential: credential) { done, total in
                if throttle.allow() { progress(ProgressEvent(id: short, status: "Pushing", current: done, total: total)) }
            }
            progress(ProgressEvent(id: short, status: "Pushed"))
        }
        return Descriptor(mediaType: media == MediaType.ociLayerTar ? MediaType.dockerLayerGzip : media, digest: digest, size: size)
    }
}
