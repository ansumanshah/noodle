import Foundation
import NoodleCore

extension ImageStore {
    // MARK: register / tag / remove

    /// Add an image built locally (commit, import, load). Writes the config blob; layers must already be in the blob store.
    @discardableResult
    public func register(config: ImageConfig, layers: [LayerRef], tags: [String] = [], parent: String = "", comment: String = "") throws -> LocalImage {
        try validateCatalog()
        var cfg = config
        cfg.rootfs = ImageConfig.RootFS(diffIDs: layers.map(\.diffID))
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try enc.encode(cfg)
        let id = try blobs.put(data)
        var images = images
        var img = images[id] ?? LocalImage(
            id: id, manifestDigest: nil, repoTags: [], repoDigests: [], config: cfg, layers: fillingUnpacked(layers),
            created: ISO8601.parse(cfg.created) ?? Date(), os: cfg.os ?? "linux", architecture: cfg.architecture ?? "arm64",
            variant: cfg.variant, parent: parent, comment: comment)
        for t in tags { Self.setTag(&images, familiar: (try ImageReference.parse(t)).familiar, on: &img) }
        images[id] = img
        try persist(images)
        return img
    }

    /// Every image sharing the layer learns its unpacked size, so `Size` does not depend on which image ran first.
    public func setUnpackedBytes(layerDigest: String, bytes: Int64) {
        var images = images
        var changed = false
        for (id, var img) in images {
            var hit = false
            for i in img.layers.indices where img.layers[i].digest == layerDigest && img.layers[i].unpackedBytes != bytes {
                img.layers[i].unpackedBytes = bytes; hit = true
            }
            if hit { images[id] = img; changed = true }
        }
        if changed { try? persist(images) }
    }

    /// Unpacked size of layers the guest has not unpacked yet: a tar is its own size, a gzip ends with its ISIZE.
    /// shortcut: a wrapped ISIZE (4 GiB), a multi-member gzip or a zstd layer stays nil and counts by blob size until unpacked.
    func fillingUnpacked(_ layers: [LayerRef]) -> [LayerRef] {
        layers.map { l in
            var l = l
            if l.unpackedBytes == nil {
                if l.mediaType == MediaType.ociLayerTar {
                    l.unpackedBytes = l.size
                } else if let n = Gzip.trailerSize(blobs.url(l.digest)), n >= l.size - l.size / 16 { l.unpackedBytes = n }
            }
            return l
        }
    }

    public func tag(_ source: String, as target: String) throws -> LocalImage {
        var img = try resolve(source)
        let ref = try ImageReference.parse(target)
        guard ref.digest == nil else { throw ImageError.invalid("invalid reference format: tag cannot contain a digest") }
        var images = images
        Self.setTag(&images, familiar: ref.familiar, on: &img)
        images[img.id] = img
        try persist(images)
        return img
    }

    /// Remove by name or id. `inUse` returns true when a container (running or not) uses the image id.
    /// Mirrors `docker rmi`: a tag with siblings is only untagged; the last reference deletes the image.
    public func remove(_ nameOrID: String, force: Bool = false,
                       inUse: @Sendable (String) -> Bool = { _ in false }) throws -> [ImageRemoval] {
        var img = try resolve(nameOrID)
        var images = images
        var out: [ImageRemoval] = []
        if img.id == buildProvider { throw ImageError.conflict("image is being used by the build worker") }
        let used = inUse(img.id)
        var taggedName: String?
        if let ref = try? ImageReference.parse(nameOrID), ref.tag != nil, img.repoTags.contains(ref.familiar) { taggedName = ref.familiar }

        if let t = taggedName {
            if img.repoTags.count > 1 || (used && force) {
                img.repoTags.removeAll { $0 == t }
                images[img.id] = img
                try persist(images)
                return [ImageRemoval(kind: .untagged, value: t)]
            }
            if used { throw ImageError.conflict("conflict: unable to remove repository reference \"\(t)\" (must force) - container is using its referenced image \(img.shortID)") }
        } else {
            if img.repoTags.count > 1 && !force {
                throw ImageError.conflict("conflict: unable to delete \(img.shortID) (must be forced) - image is referenced in multiple repositories")
            }
            if used {
                guard force else { throw ImageError.conflict("conflict: unable to delete \(img.shortID) (cannot be forced) - image is being used by a container") }
                for t in img.repoTags { out.append(ImageRemoval(kind: .untagged, value: t)) }
                img.repoTags = []
                images[img.id] = img
                try persist(images)
                return out
            }
        }
        for t in img.repoTags { out.append(ImageRemoval(kind: .untagged, value: t)) }
        for d in img.repoDigests { out.append(ImageRemoval(kind: .untagged, value: d)) }
        images[img.id] = nil
        out.append(ImageRemoval(kind: .deleted, value: img.id))
        try persist(images)
        collectBlobs()
        return out
    }
}
