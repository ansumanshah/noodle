import Foundation
import NoodleCore

/// One tag can stand for the same image built for several platforms, such as Intel and ARM. Each platform is a
/// `LocalImage` of its own. They share a tag only while they come from one registry index or one build.
extension LocalImage {
    public var platform: Platform {
        Platform.parse("\(os)/\(architecture)" + (variant.map { $0.isEmpty ? "" : "/" + $0 } ?? ""))
            ?? Platform(os: os, architecture: architecture, variant: variant)
    }

    public func runs(on wanted: Platform) -> Bool {
        wanted.os == platform.os && wanted.architecture == platform.architecture
            && (wanted.variant == nil || wanted.variant == platform.variant)
    }
}

extension ImageStore {
    /// Every image a tag or a repository digest stands for, the Mac's own platform first. Empty for an ID.
    public func named(_ reference: String) -> [LocalImage] {
        guard let ref = try? ImageReference.parse(reference) else { return [] }
        if ref.tag != nil {
            let tagged = images.values.filter { $0.repoTags.contains(ref.familiar) }
            if !tagged.isEmpty { return ordered(tagged) }
        }
        guard let digest = ref.digest else { return [] }
        return ordered(images.values.filter { Self.hasDigest($0, digest, ref) })
    }

    /// The Mac's own platform first, then a fixed order, so a tag never means one image now and another later.
    func ordered(_ found: [LocalImage]) -> [LocalImage] {
        found.sorted {
            let a = $0.runs(on: defaultPlatform), b = $1.runs(on: defaultPlatform)
            return a == b ? ($0.platform.description, $0.id) < ($1.platform.description, $1.id) : a
        }
    }

    static func hasDigest(_ image: LocalImage, _ digest: String, _ ref: ImageReference) -> Bool {
        image.repoDigests.contains { $0.hasSuffix("@" + digest) && sameRepo($0, ref) }
    }

    /// Moves `familiar` to `img`, taking it from every other image. `sharing`: images of other platforms that keep it.
    static func setTag(_ images: inout [String: LocalImage], familiar: String, on img: inout LocalImage, sharing: Set<String> = []) {
        for (k, var other) in images where other.id != img.id && other.repoTags.contains(familiar) {
            if sharing.contains(k), other.platform != img.platform { continue }
            other.repoTags.removeAll { $0 == familiar }
            images[k] = other
        }
        if !img.repoTags.contains(familiar) { img.repoTags.append(familiar) }
    }

    /// Tags a pulled image. Images of other platforms keep the tag when they came from the same registry index.
    static func setPulledTag(_ images: inout [String: LocalImage], _ familiar: String, on img: inout LocalImage, from repoDigest: String, takingTag: Bool) {
        let siblings = Set(images.values.filter { $0.repoDigests.contains(repoDigest) }.map(\.id))
        let platform = img.platform
        if !takingTag, images.values.contains(where: { $0.repoTags.contains(familiar) && $0.platform != platform && !siblings.contains($0.id) }) { return }
        setTag(&images, familiar: familiar, on: &img, sharing: siblings)
    }
}
