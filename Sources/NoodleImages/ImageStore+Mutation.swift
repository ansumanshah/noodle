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

    /// Tags every platform `source` names, so a copy of a tag still holds all of them. An ID tags that one image.
    public func tag(_ source: String, as target: String) throws -> LocalImage {
        let preferred = try resolve(source)
        let ref = try ImageReference.parse(target)
        guard ref.digest == nil else { throw ImageError.invalid("invalid reference format: tag cannot contain a digest") }
        let named = named(source)
        var images = images
        for var img in named.isEmpty ? [preferred] : named {
            Self.setTag(&images, familiar: ref.familiar, on: &img, sharing: Set(named.map(\.id)))
            images[img.id] = img
        }
        try persist(images)
        return images[preferred.id] ?? preferred
    }

    /// Remove by name or id. `inUse` returns true when a container (running or not) uses the image id.
    /// Mirrors `docker rmi`: a tag with siblings is only untagged; the last reference deletes the image. A name goes
    /// from every platform it stands for, or from none when one of them has to stay.
    /// `platforms` narrows it to those.
    public func remove(_ nameOrID: String, platforms: [Platform] = [], force: Bool = false,
                       inUse: @Sendable (String) -> Bool = { _ in false }) throws -> [ImageRemoval] {
        let named = named(nameOrID)
        var images = images
        var out: [ImageRemoval] = []
        let all = named.isEmpty ? [try resolve(nameOrID)] : named
        for wanted in platforms where !all.contains(where: { $0.runs(on: wanted) }) { throw ImageError.notFound("\(nameOrID) for platform \(wanted)") }
        for img in all where platforms.isEmpty || platforms.contains(where: { img.runs(on: $0) }) {
            if img.id == buildProvider { throw ImageError.conflict("image is being used by the build worker") }
            for removal in try Self.remove(img, as: nameOrID, force: force, used: inUse(img.id), from: &images)
            where !out.contains(removal) { out.append(removal) }
        }
        try persist(images)
        if out.contains(where: { $0.kind == .deleted }) { collectBlobs() }
        return out
    }

    private static func remove(_ image: LocalImage, as nameOrID: String, force: Bool, used: Bool,
                               from images: inout [String: LocalImage]) throws -> [ImageRemoval] {
        var img = image
        var taggedName: String?
        if let ref = try? ImageReference.parse(nameOrID), ref.tag != nil, img.repoTags.contains(ref.familiar) { taggedName = ref.familiar }

        if let t = taggedName {
            if img.repoTags.count > 1 || (used && force) {
                img.repoTags.removeAll { $0 == t }
                images[img.id] = img
                return [ImageRemoval(kind: .untagged, value: t)]
            }
            if used { throw ImageError.conflict("conflict: unable to remove repository reference \"\(t)\" (must force) - container is using its referenced image \(img.shortID)") }
        } else {
            if img.repoTags.count > 1 && !force {
                throw ImageError.conflict("conflict: unable to delete \(img.shortID) (must be forced) - image is referenced in multiple repositories")
            }
            if used {
                guard force else { throw ImageError.conflict("conflict: unable to delete \(img.shortID) (cannot be forced) - image is being used by a container") }
                let tags = img.repoTags
                img.repoTags = []
                images[img.id] = img
                return tags.map { ImageRemoval(kind: .untagged, value: $0) }
            }
        }
        images[img.id] = nil
        return (img.repoTags + img.repoDigests).map { ImageRemoval(kind: .untagged, value: $0) } + [ImageRemoval(kind: .deleted, value: img.id)]
    }
}
