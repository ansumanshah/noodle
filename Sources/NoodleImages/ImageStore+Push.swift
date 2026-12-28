import Foundation
import NoodleCore

extension ImageStore {
    // MARK: push

    /// The repository path of `source` when it is on `ref`'s registry, which is the only place a mount can come from.
    static func sameRegistryPath(_ source: String?, as ref: ImageReference) -> String? {
        guard let source, let s = try? ImageReference.parse(source), s.registryHost == ref.registryHost, s.path != ref.path else { return nil }
        return s.path
    }

    /// Pushes a tag. Held for several platforms, each one is uploaded and the tag names an index of them, so every
    /// computer pulls its own. `platform` pushes only that one.
    public func push(_ reference: String, platform: Platform? = nil, credential: RegistryCredential? = nil,
                     progress: @escaping ProgressHandler) async throws -> String {
        let ref = try ImageReference.parse(reference)
        guard let tag = ref.tag ?? ref.digest else { throw ImageError.invalid("no tag") }
        let source = ref.tag != nil ? ref.familiar : reference
        let preferred = try resolve(source, platform: platform)
        try validateCatalog()
        progress(ProgressEvent(status: "The push refers to repository [\(ref.name)]"))
        let all = platform == nil && ref.tag != nil ? named(source) : []
        guard all.count > 1 else {
            let pushed = try await pushImage(preferred, to: ref, as: tag, credential: credential, progress: progress)
            progress(ProgressEvent(status: "\(tag): digest: \(pushed.digest) size: \(pushed.size)"))
            try recordPush([(preferred.id, pushed.digest)], digest: pushed.digest, of: ref)
            return pushed.digest
        }
        var pushed: [(id: String, manifest: Descriptor)] = []
        // Nothing refers to these manifests until the last platform is up: a prune meanwhile must not collect them.
        defer { unpin(pushed.map(\.manifest.digest)) }
        for img in all {
            progress(ProgressEvent(status: "Pushing \(img.platform)"))
            var manifest = try await pushImage(img, to: ref, as: nil, credential: credential, progress: progress)
            pin([manifest.digest])
            manifest.platform = PlatformSpec(architecture: img.architecture, os: img.os, variant: img.variant)
            pushed.append((img.id, manifest))
        }
        let (data, type) = try index(of: all, pushed.map(\.manifest))
        let digest = try await registry.pushManifest(ref, reference: tag, data: data, mediaType: type, credential: credential)
        progress(ProgressEvent(status: "\(tag): digest: \(digest) size: \(data.count)"))
        _ = try? blobs.put(data)
        try recordPush(pushed.map { ($0.id, $0.manifest.digest) }, digest: digest, of: ref)
        return digest
    }

    /// The index the images were pulled with when it names exactly these manifests, so the digest stays. Else a new one.
    private func index(of all: [LocalImage], _ manifests: [Descriptor]) throws -> (Data, String) {
        let digests = Set(manifests.map(\.digest))
        let shared = all.dropFirst().reduce(Set(all[0].repoDigests)) { $0.intersection($1.repoDigests) }
        for repoDigest in shared.sorted() {
            guard let at = repoDigest.lastIndex(of: "@"), let data = try? blobs.read(String(repoDigest[repoDigest.index(after: at)...])),
                  let index = try? JSONDecoder().decode(Manifest.self, from: data), let children = index.manifests,
                  children.count == digests.count, Set(children.map(\.digest)) == digests else { continue }
            return (data, index.mediaType ?? MediaType.ociIndex)
        }
        struct Out: Encodable {
            var schemaVersion = 2
            var mediaType: String
            var manifests: [Descriptor]
        }
        let oci = manifests.contains { $0.mediaType == MediaType.ociManifest }
        let type = oci ? MediaType.ociIndex : MediaType.dockerManifestList
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try enc.encode(Out(mediaType: type, manifests: manifests)), type)
    }

    /// Keeps what was pushed, so a build pinned to `name@digest` finds it here (prune keeps repo digests' blobs).
    /// The catalog may have changed during the upload: the digest goes on each image as it is now, if it still exists.
    private func recordPush(_ pushed: [(id: String, manifest: String)], digest: String, of ref: ImageReference) throws {
        var images = images
        let repoDigest = ref.familiarName + "@" + digest
        for (id, manifest) in pushed {
            guard var updated = images[id] else { continue }
            if manifest != digest { updated.manifestDigest = manifest }
            if !updated.repoDigests.contains(repoDigest) { updated.repoDigests.append(repoDigest) }
            images[id] = updated
        }
        try persist(images)
    }

    /// Uploads one image's layers, config and manifest. `name` is the tag, or nil to store the manifest by its digest only.
    private func pushImage(_ img: LocalImage, to ref: ImageReference, as name: String?, credential: RegistryCredential?,
                           progress: @escaping ProgressHandler) async throws -> Descriptor {
        // Layers: gzip anything stored as plain tar.
        var descriptors: [Descriptor] = []
        for layer in img.layers {
            descriptors.append(try await pushLayer(layer, to: ref, credential: credential, progress: progress))
        }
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
        let data: Data, type: String
        if let original = originalManifest(img, layers: descriptors) {
            (data, type) = original
        } else {
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            data = try enc.encode(Out(config: Descriptor(mediaType: MediaType.dockerConfig, digest: img.id, size: Int64(cfgData.count)), layers: descriptors))
            type = MediaType.dockerManifest
        }
        let digest = try await registry.pushManifest(ref, reference: name ?? Digest.sha256(data), data: data, mediaType: type, credential: credential)
        _ = try? blobs.put(data)
        return Descriptor(mediaType: type, digest: digest, size: Int64(data.count))
    }

    /// The manifest the image was pulled with, when it still names exactly this config and these layer blobs. Pushing
    /// those bytes keeps the manifest digest, so an unchanged pulled image keeps its repo digest.
    func originalManifest(_ img: LocalImage, layers: [Descriptor]) -> (Data, String)? {
        guard let d = img.manifestDigest, blobs.has(d), let data = try? blobs.read(d),
              let m = try? JSONDecoder().decode(Manifest.self, from: data), m.manifests == nil, m.config?.digest == img.id,
              m.layers?.map(\.digest) == layers.map(\.digest), m.layers?.map(\.mediaType) == layers.map(\.mediaType) else { return nil }
        return (data, m.mediaType ?? MediaType.ociManifest)
    }
}
