import Foundation

/// Models the user pinned, kept in `<root>/models/pinned.json` so the CLI and app agree. A pinned model never
/// idle-unloads, and the memory guard leaves it alone until pressure is critical. Like the keep-alive, a running
/// server reads it at launch.
public enum ModelPinSetting {
    public static func file(root: URL) -> URL { root.appendingPathComponent("models/pinned.json") }

    public static func pinned(root: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: file(root: root)),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    public static func isPinned(_ id: String, root: URL) -> Bool { pinned(root: root).contains(id) }

    public static func set(_ id: String, pinned: Bool, root: URL) throws {
        var ids = Self.pinned(root: root)
        if pinned { ids.insert(id) } else { ids.remove(id) }
        let target = file(root: root)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(ids.sorted()).write(to: target, options: .atomic)
    }

    /// The idle-eviction seconds to launch with: a pinned model is never evicted.
    public static func idleEvictSeconds(_ keepAlive: LocalModelKeepAlive, pinned: Bool) throws -> UInt32? {
        pinned ? nil : try keepAlive.idleEvictSeconds()
    }
}
