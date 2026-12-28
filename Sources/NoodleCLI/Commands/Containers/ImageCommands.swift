import Foundation

private let imageUsage = "usage: noodle image list [--json] | rm IMAGE | layers IMAGE [--json]"

/// `noodle image list|rm`. `layers` reads the local catalog and stays in `Builds.swift`.
func cmdImages(_ args: [String]) {
    let engine = ContainerEngine(socketPath: socketPath)
    do {
        switch args.first {
        case "list" where args.count == 1 || args == ["list", "--json"]:
            let images = try engine.images().map { image -> [String: Any] in
                ["id": image["Id"] as? String ?? "", "size": image["Size"] as? Int ?? 0,
                 "tags": (image["RepoTags"] as? [String] ?? []).filter { $0 != "<none>:<none>" }]
            }
            if args.count == 2 { jsonOut(["schemaVersion": 1, "images": images]); return }
            if images.isEmpty { out("No images."); return }
            for image in images {
                let tags = image["tags"] as? [String] ?? []
                let id = (image["id"] as? String ?? "").replacingOccurrences(of: "sha256:", with: "").prefix(12)
                out("\(tags.isEmpty ? "<none>" : tags.joined(separator: ", "))  \(id)  \((image["size"] as? Int ?? 0) / 1_000_000) MB")
            }
        case "rm" where args.count == 2 && !args[1].hasPrefix("-"):
            try engine.removeImage(args[1])
            out(args[1])
        default: usageDie(imageUsage + "\nFor other image commands, use docker --context noodle image.")
        }
    } catch { die(error) }
}
