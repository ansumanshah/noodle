import Foundation
import NoodleCore

extension Engine {
    /// `POST /noodle/disk/reclaim`: trim the data disk so blocks freed in the guest leave `data.img` (ADR 0026).
    /// Boots the main VM when it sleeps; the privileged containers VM only when removals wait for it.
    public func reclaimDisk() async throws -> UInt64 {
        // Removals made while a VM slept wait for its preparation; a bare trim would find nothing to free.
        try await ensureGuest()
        await applyPendingRemovals(main, layers: false)
        if !pendingLists(workload).isEmpty, workloadHasDisk(), (try? await ensureGuest(workload)) != nil {
            await applyPendingRemovals(workload, layers: false)
        }
        var total = try await Self.trimmed { try await self.main.guest.call(GuestOp.trim) }
        if await workload.guest.isConnected {
            let more = try? await Self.trimmed { try await self.workload.guest.call(GuestOp.trim, boot: false, activity: false) }
            total = Self.saturatingSum(total, [more ?? 0])
        }
        return total
    }

    /// Bytes one guest trimmed. An older guest without the op (ENOSYS) trimmed nothing; other errors propagate.
    nonisolated static func trimmed(_ call: @Sendable () async throws -> [String: JSONValue]) async throws -> UInt64 {
        do {
            return (try await call())["bytes"]?.int.flatMap { UInt64(exactly: $0) } ?? 0
        } catch let e as GuestError where e.reported && e.errno == 38 { return 0 }
    }

    /// A removal just freed blocks in a guest: trim 2 seconds after the last one, so a prune or a `run --rm` loop
    /// costs one trim. Armed only by a removal. If the main VM slept through it, boot it: people clean up when nothing
    /// runs, and the next boot could be days away. It sleeps again after its usual idle time.
    /// `mayBoot: false` is for the trim a boot itself arms.
    func scheduleTrim(mayBoot: Bool = true) {
        let armed = trimDue != nil
        trimMayBoot = trimMayBoot || mayBoot
        trimDue = .now + Self.trimDelay
        guard !armed else { return }
        Task {
            while let due = trimDue, due > .now { try? await Task.sleep(until: due, tolerance: .milliseconds(200)) }
            let boot = trimMayBoot
            trimDue = nil; trimMayBoot = false
            guard !shuttingDown else { return }
            let waiting = !pendingLists(main).isEmpty && FileManager.default.fileExists(atPath: paths.dataDisk.path)
            // A running VM may still need this: it can have booted without its preparation.
            if boot, waiting, (try? await ensureGuest()) != nil { await applyPendingRemovals(main, layers: false) }
            for rt in runtimes where await rt.guest.isConnected { _ = try? await rt.guest.call(GuestOp.trim, boot: false, activity: false) }
        }
    }
    nonisolated static let trimDelay = Duration.seconds(2)

    /// Send queued removals to a VM that is up; never boots one, and what fails stays queued. Layers go only while the VM
    /// is being prepared: later, a queued layer may have been pulled again and be in use.
    func applyPendingRemovals(_ rt: GuestRuntime, layers: Bool) async {
        let r = pendingLists(rt)
        if layers, !r.layers.isEmpty,
           (try? await rt.guest.call(GuestOp.layerRemove, ["digests": .strings(r.layers)], boot: false)) != nil {
            updatePending(rt) { $0.layers.removeAll { r.layers.contains($0) } }
            scheduleSave()
        }
        for id in r.containers {
            guard (try? await rt.guest.call(GuestOp.remove, ["container": .string(id)], boot: false)) != nil else { continue }
            updatePending(rt) { $0.containers.removeAll { $0 == id } }
            scheduleSave()
        }
        for name in r.volumes {
            try? await withLock("volume:\(name)") { try await removePendingGuestVolume(name, rt) }
        }
    }
}
