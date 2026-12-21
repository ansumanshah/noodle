import Foundation
import NoodleCore

/// Homes from before ADR 0030 hold layers the VM unpacked without a tar index, so their Mac blob never went.
/// Unpacking such a layer again gives its verified bundle an index; the usual exact path then deletes the blob.
/// Each layer is offered once, ever: the tried digests are kept beside the catalog.
extension ImageStore {
    var migrationFile: URL { paths.root.appendingPathComponent("layer-migration.json") }

    /// Layers that still have a Mac blob which could be made again, that the VM has not reported exact, and that were
    /// not tried before. One per digest.
    public func migrationCandidates() -> [LayerRef] {
        loadMigrationTried()
        var seen = Set<String>()
        var out: [LayerRef] = []
        for img in images.values.sorted(by: { $0.id < $1.id }) {
            for l in img.layers where !l.isVMOnly && !exactInVM.contains(l.digest) && !migrationTried.contains(l.digest) {
                guard seen.insert(l.digest).inserted, blobs.has(l.digest), canRestore(l) else { continue }
                out.append(l)
            }
        }
        return out
    }

    /// The candidates whose Mac blob may go: a plain tar the VM gives back as is, or a pulled layer that a registry it
    /// came from still serves (`probe` answers a HEAD for one source repository). The rest keep their blob for good.
    public func migrationServable(_ todo: [LayerRef], probe: @Sendable (String, LayerRef) async -> Bool) async -> [LayerRef] {
        var ok: [LayerRef] = []
        var kept: [String] = []
        for l in todo {
            if l.guestMedia == "tar", l.digest == l.diffID { ok.append(l); continue }
            var served = false
            for s in sources(l) where !served { served = await probe(s, l) }
            if served { ok.append(l) } else { kept.append(l.digest) }
        }
        markMigrationTried(kept)
        return ok
    }

    /// `migrationServable` asking the registry. Unreachable counts as not served, so the blob stays.
    public func migrationServable(_ todo: [LayerRef]) async -> [LayerRef] {
        let registry = registry
        return await migrationServable(todo) { source, l in
            guard let ref = try? ImageReference.parse(source + "@" + l.digest) else { return false }
            return (try? await registry.blobExists(ref, digest: l.digest)) == true
        }
    }

    /// Unpacks each layer again, one at a time. A layer whose image was removed meanwhile is skipped, and a failing layer
    /// is marked tried so it is not sent again; only `vmGone` stops the loop, leaving the rest for the next boot.
    /// Returns how many were unpacked.
    public func migrate(_ todo: [LayerRef], unpack: @Sendable (LayerRef) async throws -> Void,
                        vmGone: @Sendable () async -> Bool) async -> Int {
        var done = 0
        for l in todo {
            guard images.values.contains(where: { $0.layers.contains { $0.digest == l.digest } }) else {
                markMigrationTried([l.digest]); continue
            }
            do {
                try await unpack(l)
                done += 1
            } catch {
                if await vmGone() { return done }
            }
            markMigrationTried([l.digest])
        }
        return done
    }

    /// The VM answered for these layers (indexed, could not be, or never will be): do not offer them again.
    public func markMigrationTried(_ digests: [String]) {
        loadMigrationTried()
        guard !Set(digests).isSubset(of: migrationTried) else { return }
        migrationTried.formUnion(digests)
        let live = Set(images.values.flatMap { $0.layers.map(\.digest) })
        try? JSONEncoder().encode(migrationTried.intersection(live).sorted()).write(to: migrationFile, options: .atomic)
    }

    func loadMigrationTried() {
        guard !migrationLoaded else { return }
        migrationLoaded = true
        if let data = try? Data(contentsOf: migrationFile), let saved = try? JSONDecoder().decode([String].self, from: data) {
            migrationTried.formUnion(saved)
        }
    }
}
