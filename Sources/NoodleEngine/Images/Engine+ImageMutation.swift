import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    // MARK: tag / remove / prune / search

    static func imageTag(repo: String, tag: String?) throws -> String {
        do {
            var ref = try ImageReference.parse(repo)
            guard ref.digest == nil else { throw ImageReference.ParseError.invalid("") }
            if let tag, !tag.isEmpty { ref = ref.withTag(tag) }
            return try ImageReference.parse(ref.familiar).familiar
        } catch { throw EngineError.badRequest("\(error)") }
    }

    public func tagImage(_ name: String, repo: String, tag: String? = nil) async throws {
        let target = try Self.imageTag(repo: repo, tag: tag)
        do {
            let img = try await imageStore.tag(name, as: target)
            emit("image", "tag", id: img.id, attributes: ["name": target])
        } catch { throw mapImageError(error, name) }
    }

    func endImageRemoval() {
        imageRemovals -= 1
        guard imageRemovals == 0 else { return }
        let waiters = imageRemovalWaiters
        imageRemovalWaiters = [:]
        for w in waiters.values { w.resume() }
    }

    /// Parks until no image removal is in flight (no polling; the actor stays free meanwhile). False after
    /// `imageRemovalWaitLimit` with a removal still running.
    func waitForImageRemovals() async -> Bool {
        guard imageRemovals > 0 else { return true }
        let id = nextRemovalWaiter; nextRemovalWaiter += 1
        let limit = imageRemovalWaitLimit
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            imageRemovalWaiters[id] = c
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                await self?.expireRemovalWaiter(id)
            }
        }
        return imageRemovals == 0
    }

    private func expireRemovalWaiter(_ id: UInt64) { imageRemovalWaiters.removeValue(forKey: id)?.resume() }

    public func removeImage(_ name: String, platforms: [String] = [], force: Bool = false) async throws -> [ImageDeleteItem] {
        imageRemovals += 1
        defer { endImageRemoval() }
        let wanted = try platforms.map { try Self.parsePlatform($0) }
        let before = Set(await imageStore.all().flatMap { $0.layers.map(\.digest) })
        let used = Set(containers.values.map(\.imageID))   // after the last await before the store call
        let removals: [ImageRemoval]
        do {
            removals = try await imageStore.remove(name, platforms: wanted, force: force, inUse: { used.contains($0) })
        } catch let e as ImageError {
            if case .conflict(let m) = e { throw EngineError.conflict(m) }
            if case .notFound(let what) = e, !wanted.isEmpty { throw EngineError.notFound("No such image: \(what)") }
            throw mapImageError(e, name)
        }
        await dropOrphanLayers(before: before)
        for r in removals { emit("image", r.kind == .deleted ? "delete" : "untag", id: r.value, attributes: ["name": r.value]) }
        return removals.map { r in
            var d = ImageDeleteItem()
            if r.kind == .untagged { d.Untagged = r.value } else { d.Deleted = r.value }
            return d
        }
    }

    /// Layers no remaining image references go to the guest's removal list.
    func dropOrphanLayers(before: Set<String>) async {
        let after = Set(await imageStore.all().flatMap { $0.layers.map(\.digest) })
        let gone = Array(before.subtracting(after))
        guard !gone.isEmpty else { return }
        await imageStore.forgetExact(gone)
        for rt in cleanupRuntimes() {
            rt.layers.subtract(gone)
            if await rt.vm.isRunning {
                _ = try? await rt.guest.call(GuestOp.layerRemove, ["digests": .strings(gone)], boot: false)
            } else { updatePending(rt) { $0.layers.append(contentsOf: gone) }; scheduleSave() }
        }
        scheduleTrim()
    }

    /// Images the daily check may remove, and the stamps to keep. An image with a container, or one seen for the first
    /// time, is stamped `now`; any other is stale once its stamp is `days` old. Stamps of images that are gone drop out.
    nonisolated static func staleImages(ids: [String], stamps: [String: Date], inUse: Set<String>, now: Date, days: Int)
        -> (stale: Set<String>, stamps: [String: Date]) {
        var kept: [String: Date] = [:], stale = Set<String>()
        for id in ids {
            guard !inUse.contains(id), let stamp = stamps[id] else { kept[id] = now; continue }
            kept[id] = stamp
            if now.timeIntervalSince(stamp) >= Double(days) * 86400 { stale.insert(id) }
        }
        return (stale, kept)
    }

    /// At most once a day, remove images unused for `image_prune_days` (ADR 0027). Called from the quiet-window
    /// reclaim, so it needs no timer and the disk trim that follows returns the space.
    func pruneUnusedImagesIfDue(now: Date = Date()) async {
        if let last = lastImagePruneCheck, now.timeIntervalSince(last) < 86400 { return }
        lastImagePruneCheck = now
        guard let days = VMSettings.load(paths: paths).imagePruneDays, days > 0 else { return }
        let ids = await imageStore.all().map(\.id)
        let plan = Self.staleImages(ids: ids, stamps: imageLastUsed, inUse: Set(containers.values.map(\.imageID)), now: now, days: days)
        imageLastUsed = plan.stamps
        scheduleSave()
        guard !plan.stale.isEmpty, let r = try? await pruneImages(only: plan.stale) else { return }
        log.notice("removed \(r.ImagesDeleted.count) image entries unused for \(days) days, \(r.SpaceReclaimed >> 20) MiB")
    }

    public func pruneImages(filters: Filters = Filters(), only: Set<String>? = nil) async throws -> ImagePruneResponse {
        imageRemovals += 1
        defer { endImageRemoval() }
        let before = Set(await imageStore.all().flatMap { $0.layers.map(\.digest) })
        let cutoff = try Self.untilCutoff(filters)
        let used = Set(containers.values.map(\.imageID))   // after the last await before the store call
        let dangling = only == nil && filters.bool("dangling") ?? true
        // Images outside the `label`, `label!` and `until` filters are kept, checked inside the store's own pass.
        let r = try await imageStore.prune(danglingOnly: dangling, inUse: used, only: only) { img in
            !filters.matchLabels(img.config.config?.labels ?? [:]) || cutoff.map { img.created >= $0 } == true
        }
        await dropOrphanLayers(before: before)
        var out = ImagePruneResponse()
        for u in r.untagged { var d = ImageDeleteItem(); d.Untagged = u; out.ImagesDeleted.append(d) }
        for x in r.deleted { var d = ImageDeleteItem(); d.Deleted = x; out.ImagesDeleted.append(d) }
        out.SpaceReclaimed = r.spaceReclaimed
        return out
    }

    public func searchImages(term: String, limit: Int = 25, filters: Filters = Filters()) async throws -> [ImageSearchItem] {
        guard !term.trimmingCharacters(in: .whitespaces).isEmpty else { throw EngineError.badRequest("search term is required") }
        guard (1...100).contains(limit) else { throw EngineError.badRequest("limit \(limit) is outside the range of [1, 100]") }
        if let bad = filters.values.keys.sorted().first(where: { !["is-official", "is-automated", "stars"].contains($0) }) {
            throw EngineError.badRequest("invalid filter '\(bad)'")
        }
        func flag(_ key: String) throws -> Bool? {
            guard let v = filters[key].first else { return nil }
            guard ["true", "false", "1", "0"].contains(v) else { throw EngineError.badRequest("invalid filter '\(key)=\(v)'") }
            return v == "true" || v == "1"
        }
        let official = try flag("is-official"), automated = try flag("is-automated")
        var stars = 0
        if let v = filters["stars"].first {
            guard let n = Int(v), n >= 0 else { throw EngineError.badRequest("invalid filter 'stars=\(v)'") }
            stars = n
        }
        let filtered = official != nil || automated != nil || stars > 0
        let results: [SearchResult]
        do {
            results = try await imageStore.search(term: term, limit: filtered ? 100 : limit, officialOnly: official == true)
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as ImageError { throw EngineError.internalError(e.description) }
        return results.filter { (official ?? $0.isOfficial) == $0.isOfficial && (automated ?? $0.isAutomated) == $0.isAutomated && $0.starCount >= stars }
            .prefix(limit).map {
                ImageSearchItem(description: $0.description, is_official: $0.isOfficial, is_automated: $0.isAutomated, name: $0.name, star_count: $0.starCount)
            }
    }
}
