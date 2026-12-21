import Foundation
import NoodleCore
import NoodleImages

// MARK: - One copy of each layer (ADR 0030)

extension Engine {
    /// The exact tar of a layer from the main VM, as a temporary file checked against its diff ID. The caller deletes it.
    /// A VM that lost the layer gets it back first (`ensureLayer` pulls a VM-only blob again).
    func vmLayerTar(_ layer: LayerRef) async throws -> URL {
        try await ensureGuest(main)
        try await ensureLayer(layer, in: main)
        let stream = try await main.guest.openStream(StreamOp.layerGet, ["digest": .string(layer.digest)])
        defer { stream.close() }
        let tmp = imageStore.blobs.tempURL()
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
            throw EngineError.internalError("cannot create \(tmp.path)")
        }
        var kept = false
        defer { if !kept { try? FileManager.default.removeItem(at: tmp) } }
        let handle = try FileHandle(forWritingTo: tmp)
        do {
            while let chunk = try await stream.readChunk() { try handle.write(contentsOf: chunk) }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        let got = try await Self.hashFile(tmp)
        guard got == layer.diffID else {
            throw EngineError.internalError("layer \(Digest.short(layer.digest)) from the VM did not verify as \(layer.diffID)")
        }
        kept = true
        return tmp
    }

    public func restoreImageBlobs(_ name: String) async throws {
        let image = try await imageStore.resolve(name)
        try await withActivity { try await imageStore.restoreBlobs(image.id) }
    }

    @concurrent static func hashFile(_ url: URL) async throws -> String { try Digest.sha256(file: url) }

    /// What an unpack sends. A tar rebuilt from the main VM is a temporary file the caller removes afterwards.
    struct UnpackSource {
        var file: URL
        var media: String
        var size: Int64
        var fromTar: Bool
        var temporary: Bool { fromTar }
    }

    /// The stream an unpack sends for `layer` into `rt`: the Mac blob when there is one; for a VM-only layer, the blob
    /// pulled again for the main VM, or the exact tar from the main VM for the workload VM.
    func unpackSource(_ layer: LayerRef, for rt: GuestRuntime) async throws -> UnpackSource {
        let blobs = imageStore.blobs
        if blobs.has(layer.digest) { return UnpackSource(file: blobs.url(layer.digest), media: layer.guestMedia, size: layer.size, fromTar: false) }
        let vmOnly = layer.isVMOnly ? true : await imageStore.isVMOnly(layer.digest)
        guard vmOnly else {
            throw EngineError.notFound("blob \(layer.digest)")
        }
        if rt === main {
            try await imageStore.refetch(layer)
            return UnpackSource(file: blobs.url(layer.digest), media: layer.guestMedia, size: layer.size, fromTar: false)
        }
        let tar = try await vmLayerTar(layer)
        let size = (try FileManager.default.attributesOfItem(atPath: tar.path)[.size] as? NSNumber)?.int64Value ?? 0
        return UnpackSource(file: tar, media: "tar", size: size, fromTar: true)
    }
}

extension Engine {
    /// After the main VM boots: layers it unpacked before tar indexes existed are unpacked again from the Mac blob,
    /// one at a time, so the guest indexes them and their blob can go. Nothing is deleted here; the exact reply does that,
    /// and only for layers a registry still serves.
    func migrateLayerCopies() async {
        let store = imageStore
        let todo = await store.migrationServable(await store.migrationCandidates())
        guard !todo.isEmpty, let r = try? await main.guest.call(GuestOp.layerHas, [
            "digests": .strings(todo.map(\.digest)), "diff_ids": .strings(todo.map(\.diffID))]) else { return }
        let present = Set(r["present"]?.array?.compactMap(\.string) ?? [])
        let exact = Set(r["exact"]?.array?.compactMap(\.string) ?? [])
        if !exact.isEmpty { try? await store.noteExact(Array(exact)) }
        // A layer the VM does not hold is unpacked when an image needs it; that unpack indexes it too.
        await store.markMigrationTried(todo.map(\.digest).filter { !present.contains($0) || exact.contains($0) })
        let epoch = main.epoch
        let redo = todo.filter { present.contains($0.digest) && !exact.contains($0.digest) }
        let done = await store.migrate(redo, unpack: { l in try await self.unpackForMigration(l) },
                                       vmGone: { await self.mainEpoch() != epoch })
        if done > 0 { scheduleTrim() }
    }

    func unpackForMigration(_ l: LayerRef) async throws {
        try await withActivity { try await unpackLayerOnce(l, imageID: nil, in: main) }
    }

    func mainEpoch() -> Int { main.epoch }
}
