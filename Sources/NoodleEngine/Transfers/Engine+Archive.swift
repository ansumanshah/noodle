import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    /// Raw tar of the merged rootfs.
    public func exportContainer(_ ref: String) async throws -> GuestStream {
        let id = try resolveContainerID(ref)
        try await ensureGuestContainer(id)
        return try await runtime(id).guest.openStream(StreamOp.export, ["container": .string(id)])
    }

    /// `GET /containers/{id}/archive`: raw tar of `path`. Parse the first header with `Engine.pathStat` for the stat header.
    public func archiveGet(_ ref: String, path: String) async throws -> GuestStream {
        let id = try resolveContainerID(ref)
        try await ensureGuestContainer(id)
        return try await runtime(id).guest.openStream(StreamOp.archiveGet, ["container": .string(id), "path": .string(path), "mounts": try await macFolders(id)])
    }

    /// `PUT /containers/{id}/archive`: write exactly `size` tar bytes, `finishWriting()`, then `readResult()`.
    public func archivePut(_ ref: String, path: String, size: Int64, copyUIDGID: Bool = false) async throws -> GuestStream {
        let id = try resolveContainerID(ref)
        if containers[id]?.hostConfig.ReadonlyRootfs == true { throw EngineError.conflict("container rootfs is marked read-only") }
        try await ensureGuestContainer(id)
        return try await runtime(id).guest.openStream(StreamOp.archivePut, ["container": .string(id), "path": .string(path), "size": .int(size), "copy_uid_gid": .bool(copyUIDGID),
                                                                              "mounts": try await macFolders(id)])
    }

    /// The Mac folders of a container that is not running, shared so that `docker cp` reaches them as it does while it runs.
    /// Held under a name of their own until the container's next exit or removal: a copy must not end the shares of a start.
    private func macFolders(_ id: String) async throws -> JSONValue {
        guard let c = containers[id], c.status != .running, c.status != .paused else { return .array([]) }
        let folders = c.guestMounts.filter { m in
            var isDirectory: ObjCBool = false
            return m.kind == "bind" && FileManager.default.fileExists(atPath: m.source, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        guard !folders.isEmpty else { return .array([]) }
        let rt = runtime(for: c)
        if rt === workload { try validateWorkloadBinds(c) }
        for m in folders { try validateBindSource(m.source) }
        return try JSONValue(encoding: try await rt.vm.setHostShares(containerID: Self.copyShares(id), mounts: folders))
    }

    /// Longer than any container ID, and hex as the VM expects.
    static func copyShares(_ id: String) -> String { id + "c0" }
}
