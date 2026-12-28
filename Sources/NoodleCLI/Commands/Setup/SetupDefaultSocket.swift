import Foundation
import NoodleCore

/// `~/.docker/run/docker.sock` is where tools that skip Docker contexts look. It becomes a link to Noodle's socket only when
/// nothing is there and no other engine's context names it, since that context would reach Noodle instead.
func setupLinkDefaultSocket() throws {
    let link = URL(fileURLWithPath: home).appendingPathComponent(".docker/run/docker.sock")
    if let target = try? setupFM.destinationOfSymbolicLink(atPath: link.path) {
        if target == socketPath { return try setupRecordLink(link, target: socketPath) }
        guard setupOwnedLink(link) else { return }
        try setupFM.removeItem(at: link)
    }
    guard !setupFM.fileExists(atPath: link.path), !setupContextsUse(link.path) else { return }
    try setupFM.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try setupRecordLink(link, target: socketPath)
    try setupFM.createSymbolicLink(atPath: link.path, withDestinationPath: socketPath)
}

private func setupContextsUse(_ socket: String) -> Bool {
    ImportNaming.contexts(dockerConfig: dockerConfigDirectory.path).contains { $0.host == "unix://" + socket }
}
