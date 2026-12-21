import Foundation
import NoodleCore

extension Engine {
    /// `GET /noodle/storage`: what uses the data folder, as one bar. Reuses the `system df` numbers inside the Linux disk and one
    /// walk of the folder on the Mac. Computed only when asked; the walk runs off the engine actor.
    public func storageUsage() async -> StorageUsage {
        let df = await diskUsage()
        let root = paths.root
        let top = await Task.detached { StorageUsage.allocatedByTopLevel(of: root) }.value
        let folder = StorageUsage.Folder(total: top.values.reduce(0, +),
                                         engine: ["data.img", "privileged", "blobs"].reduce(0) { $0 + (top[$1] ?? 0) },
                                         models: top["models"] ?? 0)
        let images = df.Images.map { i in
            StorageUsage.Image(id: i.Id, dangling: Self.isDangling(tags: i.RepoTags, digests: i.RepoDigests), size: i.Size)
        }
        let containers = df.Containers.map { c in
            StorageUsage.Container(running: ["running", "paused", "restarting"].contains(c.State), imageID: c.ImageID, size: c.SizeRw ?? 0)
        }
        let volumes = df.Volumes.reduce(Int64(0)) { $0 + max(0, $1.UsageData?.Size ?? 0) }
        // shortcut: build cache lives inside data.img and has no size of its own yet, so it falls under other files.
        var usage = StorageUsage.split(folder: folder, layers: df.LayersSize, images: images, containers: containers, volumes: volumes)
        usage.location = root.path
        return usage
    }

    /// The image store prunes only an image with no tag and no digest; `<none>` placeholders are not references.
    nonisolated static func isDangling(tags: [String], digests: [String]) -> Bool {
        tags.allSatisfy { $0.hasPrefix("<none>") } && digests.allSatisfy { $0.hasPrefix("<none>") }
    }
}
