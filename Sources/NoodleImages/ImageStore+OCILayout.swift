import Foundation
import NoodleCore

/// The OCI image layout Docker 25 and later write into a `docker save` archive beside `manifest.json`:
/// `oci-layout`, one OCI manifest blob per image and `index.json` naming each tag. Config and layer blobs
/// live at `blobs/sha256/<hex>`, the paths `manifest.json` also points at.
struct SaveOCILayout {
    private var entries: [[String: Any]] = []

    /// The images a save names, each with only the tags Docker writes for it: the tag asked for, every tag of a
    /// repository named without one, none for an ID. One image named twice is written once with both tags.
    static func named(_ items: [(name: String, image: LocalImage)]) -> [LocalImage] {
        var out: [LocalImage] = []
        for (name, image) in items {
            var tags: [String] = []
            if let ref = try? ImageReference.parse(name), !name.hasPrefix("sha256:"), image.id.dropFirst(7).hasPrefix(name) == false {
                let nameOnly = ref.digest == nil && !(name.split(separator: "/").last ?? "").contains(":")
                tags = image.repoTags.filter { tag in
                    nameOnly ? (try? ImageReference.parse(tag))?.name == ref.name : tag == ref.familiar
                }
            }
            if let i = out.firstIndex(where: { $0.id == image.id }) {
                out[i].repoTags += tags.filter { !out[i].repoTags.contains($0) }
            } else {
                var copy = image
                copy.repoTags = tags
                out.append(copy)
            }
        }
        return out
    }

    static func blobPath(_ digest: String) -> String { "blobs/sha256/" + digest.dropFirst(7) }

    static func layerMediaType(_ stored: String) -> String {
        switch MediaType.guestMedia(forLayer: stored) {
        case "tar": return MediaType.ociLayerTar
        case "zstd": return MediaType.ociLayerZstd
        default: return MediaType.ociLayerTar + "+gzip"
        }
    }

    /// Writes the image's manifest blob (once) and records one index entry per tag, or one untagged entry.
    /// `layers`: each layer's digest, size and media type as written to the archive.
    mutating func add(_ img: LocalImage, configSize: Int, layers: [(digest: String, size: Int64, mediaType: String)],
                      to w: TarWriter, written: inout Set<String>) throws {
        let manifest: [String: Any] = [
            "schemaVersion": 2, "mediaType": MediaType.ociManifest,
            "config": ["mediaType": "application/vnd.oci.image.config.v1+json", "digest": img.id, "size": configSize] as [String: Any],
            "layers": layers.map { ["mediaType": Self.layerMediaType($0.mediaType), "digest": $0.digest, "size": $0.size] as [String: Any] },
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .withoutEscapingSlashes])
        let digest = Digest.sha256(data)
        if written.insert(Self.blobPath(digest)).inserted { try w.addFile(Self.blobPath(digest), data: data) }
        let descriptor: [String: Any] = ["mediaType": MediaType.ociManifest, "digest": digest, "size": data.count]
        if img.repoTags.isEmpty { entries.append(descriptor) }
        for tag in img.repoTags {
            guard let ref = try? ImageReference.parse(tag) else { continue }
            var entry = descriptor
            entry["annotations"] = ["io.containerd.image.name": ref.description, "org.opencontainers.image.ref.name": ref.reference]
            entries.append(entry)
        }
    }

    func finish(_ w: TarWriter) throws {
        try w.addFile("oci-layout", data: Data(#"{"imageLayoutVersion":"1.0.0"}"#.utf8))
        let index: [String: Any] = ["schemaVersion": 2, "mediaType": MediaType.ociIndex, "manifests": entries]
        try w.addFile("index.json", data: JSONSerialization.data(withJSONObject: index, options: [.sortedKeys, .withoutEscapingSlashes]))
    }
}
