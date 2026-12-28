import Foundation
import NoodleCore
import NoodleImages

extension Engine {

    // MARK: list / inspect

    func summary(_ img: LocalImage) -> ImageSummary {
        var s = ImageSummary()
        s.Id = img.id; s.ParentId = img.parent
        s.RepoTags = img.repoTags.isEmpty ? ["<none>:<none>"] : img.repoTags
        s.RepoDigests = img.repoDigests.isEmpty ? ["<none>@<none>"] : img.repoDigests
        if img.repoTags.isEmpty && img.repoDigests.isEmpty { s.RepoTags = []; s.RepoDigests = [] }
        s.Created = Int64(img.created.timeIntervalSince1970)
        s.Size = img.size; s.VirtualSize = img.size
        s.Labels = img.config.config?.labels ?? [:]
        s.Containers = containers.values.filter { $0.imageID == img.id }.count
        return s
    }

    func manifestSummary(_ img: LocalImage) -> ImageManifestSummary {
        let platform = ImageManifestSummary.Platform(architecture: img.architecture, os: img.os, variant: img.variant)
        let content = img.layers.reduce(Int64(0)) { $0 + $1.size }
        let digest = img.manifestDigest ?? img.id
        return ImageManifestSummary(
            ID: img.id,
            Descriptor: .init(mediaType: MediaType.ociManifest, digest: digest, size: imageStore.blobs.size(digest) ?? 0, platform: platform),
            Size: .init(Content: content, Total: content + img.size),
            ImageData: .init(Platform: platform, Size: .init(Unpacked: img.size),
                             Containers: containers.values.filter { $0.imageID == img.id }.map(\.id).sorted()))
    }

    private func imageFilter(_ filters: Filters) -> ImageListFilter {
        var f = ImageListFilter()
        f.references = filters["reference"]; f.dangling = filters.bool("dangling"); f.labels = filters["label"]
        f.before = filters["before"].first; f.since = filters["since"].first
        return f
    }

    /// A tag several platforms share is one line, as in Docker: the image a plain name stands for, with the size of all of
    /// them. Tags of one image that hold different platforms are lines of their own. `all` lists every image on its own.
    public func listImages(all: Bool = false, manifests: Bool = false, filters: Filters = Filters()) async -> [ImageSummary] {
        let f = imageFilter(filters)
        let found = await imageStore.list(all: all, filter: f)
        // Asked for by name, an image is listed under the names that match, not under its others.
        func line(_ img: LocalImage) -> ImageSummary {
            var s = summary(img)
            guard !f.references.isEmpty else { return s }
            s.RepoTags = img.repoTags.filter(f.matchesReference)
            let repositories = Set(s.RepoTags.map(ImageListFilter.repository))
            s.RepoDigests = img.repoDigests.filter { repositories.contains(ImageListFilter.repository($0)) }
            return s
        }
        guard !all else { return found.map { img in
            var s = line(img)
            if manifests { s.Manifests = [manifestSummary(img)] }
            return s
        } }
        let ids = Set(found.map(\.id))
        // The image a line stands for -> its lines: the tags that hold the same platforms.
        var shown: [String: [(tags: [String], every: [LocalImage])]] = [:]
        var seen = Set<String>()
        for tag in found.flatMap({ line($0).RepoTags }) where seen.insert(tag).inserted {
            let holders = await imageStore.named(tag).filter { ids.contains($0.id) }
            guard let first = holders.first else { continue }
            if let same = shown[first.id]?.firstIndex(where: { $0.every.map(\.id) == holders.map(\.id) }) {
                shown[first.id]?[same].tags.append(tag)
            } else { shown[first.id, default: []].append(([tag], holders)) }
        }
        return found.flatMap { img -> [ImageSummary] in
            guard let lines = shown[img.id] else { return img.repoTags.isEmpty ? [line(img)] : [] }
            return lines.map { tags, every in
                var s = line(img)
                s.RepoTags = s.RepoTags.filter(tags.contains)
                if manifests { s.Manifests = every.map { manifestSummary($0) } }
                guard every.count > 1 else { return s }
                s.Size = every.reduce(0) { $0 + $1.size }; s.VirtualSize = s.Size
                s.Containers = every.reduce(0) { n, image in n + containers.values.filter { $0.imageID == image.id }.count }
                return s
            }
        }
    }

    func containerConfig(from c: ImageConfig.RuntimeConfig?) -> ContainerConfig {
        var cfg = ContainerConfig()
        guard let c else { return cfg }
        cfg.User = c.user ?? ""; cfg.Env = c.env; cfg.Cmd = c.cmd; cfg.Entrypoint = c.entrypoint; cfg.WorkingDir = c.workingDir ?? ""
        cfg.Labels = c.labels; cfg.ExposedPorts = c.exposedPorts?.mapValues { _ in EmptyStruct() }
        cfg.Volumes = c.volumes?.mapValues { _ in EmptyStruct() }; cfg.StopSignal = c.stopSignal; cfg.Shell = c.shell
        if let h = c.healthcheck {
            var hc = HealthConfig()
            hc.Test = h.test; hc.Interval = h.interval; hc.Timeout = h.timeout
            hc.StartPeriod = h.startPeriod; hc.StartInterval = h.startInterval; hc.Retries = h.retries
            cfg.Healthcheck = hc
        }
        return cfg
    }

    public func inspectImage(_ name: String, platform: String? = nil, manifests: Bool = false) async throws -> ImageInspect {
        let img = try await localImage(name, platform: platform)
        var i = ImageInspect()
        i.Id = img.id; i.RepoTags = img.repoTags; i.RepoDigests = img.repoDigests; i.Parent = img.parent; i.Comment = img.comment
        i.Created = img.config.created ?? ISO8601.string(img.created); i.Author = img.config.author ?? ""
        i.Config = containerConfig(from: img.config.config)
        i.Architecture = img.architecture; i.Variant = img.variant; i.Os = img.os
        i.Size = img.size; i.VirtualSize = img.size
        i.RootFS.Layers = img.layers.map(\.diffID)
        // Compose looks here for the platform a service names, and pulls again when it finds none.
        let every = manifests ? await imageStore.named(name) : []
        if every.count > 1 { i.Manifests = every.map { manifestSummary($0) } }
        return i
    }

    public func imageHistory(_ name: String, platform: String? = nil) async throws -> [ImageHistoryEntry] {
        let img = try await localImage(name, platform: platform)
        do {
            return try await imageStore.history(img.id).map {
                ImageHistoryEntry(Id: $0.id, Created: Int64($0.created.timeIntervalSince1970), CreatedBy: $0.createdBy,
                                  Tags: $0.tags, Size: $0.size, Comment: $0.comment)
            }
        } catch { throw mapImageError(error, name) }
    }
}

extension ImageError {
    var isNotFound: Bool { if case .notFound = self { return true }; return false }
}
