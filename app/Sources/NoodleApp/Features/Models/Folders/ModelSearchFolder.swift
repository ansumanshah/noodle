import Foundation

/// A folder attached to one or more chats for search. Only a bookmark is kept; the folder is never copied.
/// The list lives in `<home>/models/folder-index/folders.json`, beside each folder's index file.
struct ModelSearchFolder: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var bookmark: Data
    var conversations: [UUID]

    /// A security-scoped bookmark, so access survives relaunch (and sandboxing, should the app adopt it).
    static func bookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    /// Resolves the bookmark; nil when the folder was deleted. A moved or renamed folder still resolves, and a stale
    /// bookmark comes back renewed in `renewed` for the caller to save.
    func resolve() -> (url: URL, renewed: Data?)? {
        var stale = false
        let url = (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard stale else { return (url, nil) }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return (url, try? Self.bookmark(for: url))
    }

    /// Runs `body` with access to the folder started, and stops it afterwards.
    func withAccess<T>(_ body: (URL) throws -> T) rethrows -> T? {
        guard let url = resolve()?.url else { return nil }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    static func listFile(home: URL) -> URL {
        ModelFolderIndex.directory(home: home).appendingPathComponent("folders.json")
    }

    static func load(home: URL) -> [ModelSearchFolder] {
        (try? Data(contentsOf: listFile(home: home))).flatMap { try? JSONDecoder().decode([ModelSearchFolder].self, from: $0) } ?? []
    }

    static func save(_ folders: [ModelSearchFolder], home: URL) throws {
        try FileManager.default.createDirectory(at: ModelFolderIndex.directory(home: home), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(folders).write(to: listFile(home: home), options: .atomic)
    }
}
