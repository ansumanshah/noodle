import Darwin
import Foundation
import NoodleCore

struct MacMachineSnapshot: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let date: Date
    let automatic: Bool
    let hasState: Bool
}

/// Snapshots are APFS clones kept inside the machine folder, so taking one is instant and costs only what later changes.
extension MacMachineFiles {
    var savedState: URL { directory.appendingPathComponent("SavedState.vzvmsave") }
    private var snapshotsDirectory: URL { directory.appendingPathComponent("Snapshots", isDirectory: true) }
    private var restoreStaging: URL { directory.appendingPathComponent(".restore-staging", isDirectory: true) }
    private var restoreReady: URL { directory.appendingPathComponent(".restore-ready", isDirectory: true) }
    private static let manifest = "Snapshot.json"
    private static let noState = "NoState"

    static func volumeType(of url: URL) -> String {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return "unknown" }
        return withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func requireAPFS(type: (URL) -> String = MacMachineFiles.volumeType) throws {
        let found = type(directory)
        guard found == "apfs" else { throw MacMachineError.needsAPFS(found) }
    }

    static func clone(_ source: URL, to destination: URL) throws {
        guard clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 else { throw posixError() }
    }

    /// Time Machine would copy the whole sparse disk, and every clone of it, on each change.
    func excludeFromBackup() {
        [disk, auxiliaryStorage, savedState, snapshotsDirectory].forEach(BackupExclusion.exclude)
    }

    private func files(in folder: URL) -> [URL] {
        [disk, auxiliaryStorage, profileURL, savedState].map { folder.appendingPathComponent($0.lastPathComponent) }
    }

    func snapshots() -> [MacMachineSnapshot] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: snapshotsDirectory, includingPropertiesForKeys: nil,
                                                                    options: .skipsHiddenFiles)) ?? []
        return folders.compactMap { folder in
            (try? Data(contentsOf: folder.appendingPathComponent(Self.manifest)))
                .flatMap { try? JSONDecoder().decode(MacMachineSnapshot.self, from: $0) }
        }
        .sorted { $0.date > $1.date }
    }

    static func nextSnapshotName(after existing: [MacMachineSnapshot]) -> String {
        let used = Set(existing.map(\.name))
        var number = existing.filter { !$0.automatic }.count + 1
        while used.contains("Snapshot \(number)") { number += 1 }
        return "Snapshot \(number)"
    }

    /// A hidden folder a running machine can save its state into before the snapshot is committed.
    func draftSnapshot(type: (URL) -> String = MacMachineFiles.volumeType) throws -> URL {
        try requireAPFS(type: type)
        // Drafts left by a crash hold disk blocks and are never listed.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: snapshotsDirectory.path)) ?? [] where old.hasPrefix(".draft-") {
            try? FileManager.default.removeItem(at: snapshotsDirectory.appendingPathComponent(old))
        }
        let draft = snapshotsDirectory.appendingPathComponent(".draft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        return draft
    }

    /// Clones the machine into `draft` and publishes it with one rename. A state already in the draft is kept;
    /// otherwise a suspended machine's saved state comes along.
    @discardableResult
    func commitSnapshot(_ draft: URL, name: String? = nil, automatic: Bool = false,
                        clone: (URL, URL) throws -> Void = MacMachineFiles.clone) throws -> MacMachineSnapshot {
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: draft) } }
        let existing = snapshots()
        for (source, target) in zip(files(in: directory), files(in: draft)) {
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            if source.lastPathComponent == savedState.lastPathComponent, !FileManager.default.fileExists(atPath: source.path) { continue }
            try clone(source, target)
        }
        let snapshot = MacMachineSnapshot(
            id: UUID(), name: name ?? (automatic ? "Before last run" : Self.nextSnapshotName(after: existing)),
            date: Date(), automatic: automatic,
            hasState: FileManager.default.fileExists(atPath: draft.appendingPathComponent(savedState.lastPathComponent).path))
        try JSONEncoder().encode(snapshot).write(to: draft.appendingPathComponent(Self.manifest), options: .atomic)
        try FileManager.default.moveItem(at: draft, to: folder(of: snapshot.id))
        published = true
        excludeFromBackup()
        // Only the last automatic snapshot is kept. The new one is in place before the old one goes.
        if automatic { for old in existing where old.automatic { try? delete(old.id) } }
        return snapshot
    }

    private func folder(of id: UUID) -> URL { snapshotsDirectory.appendingPathComponent(id.uuidString, isDirectory: true) }

    func delete(_ id: UUID) throws { try FileManager.default.removeItem(at: folder(of: id)) }

    /// All or nothing: everything is cloned aside first, one rename commits, and a restore cut short after that
    /// rename is finished by `finishRestore` before the machine is next used. The machine must be off.
    func restore(_ id: UUID, type: (URL) -> String = MacMachineFiles.volumeType,
                 clone: (URL, URL) throws -> Void = MacMachineFiles.clone) throws {
        try requireAPFS(type: type)
        try finishRestore()
        try FileManager.default.createDirectory(at: restoreStaging, withIntermediateDirectories: false)
        do {
            let source = folder(of: id)
            for (saved, staged) in zip(files(in: source), files(in: restoreStaging)) {
                if saved.lastPathComponent == savedState.lastPathComponent, !FileManager.default.fileExists(atPath: saved.path) {
                    try Data().write(to: restoreStaging.appendingPathComponent(Self.noState))
                    continue
                }
                try clone(saved, staged)
            }
            try FileManager.default.moveItem(at: restoreStaging, to: restoreReady)
        } catch {
            try? FileManager.default.removeItem(at: restoreStaging)
            throw error
        }
        try finishRestore()
    }

    /// Safe to call at any time: it discards an uncommitted restore and completes a committed one.
    func finishRestore() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: restoreStaging.path) { try manager.removeItem(at: restoreStaging) }
        guard manager.fileExists(atPath: restoreReady.path) else { return }
        let marker = restoreReady.appendingPathComponent(Self.noState)
        if manager.fileExists(atPath: marker.path) {
            if manager.fileExists(atPath: savedState.path) { try manager.removeItem(at: savedState) }
            try manager.removeItem(at: marker)
        }
        for (staged, live) in zip(files(in: restoreReady), files(in: directory)) where manager.fileExists(atPath: staged.path) {
            guard rename(staged.path, live.path) == 0 else { throw Self.posixError() }
        }
        try manager.removeItem(at: restoreReady)
    }

    /// A second machine that shares every block with this one until either changes. It gets its own identity, and
    /// no saved state: that only resumes on the machine that wrote it.
    func duplicate(identifier: Data, macAddress: String,
                   type: (URL) -> String = MacMachineFiles.volumeType) throws -> MacMachineFiles {
        try requireAPFS(type: type)
        let parent = directory.deletingLastPathComponent()
        let stage = try Self.stage(in: parent)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: stage.directory) } }
        try Self.clone(disk, to: stage.disk)
        try Self.clone(auxiliaryStorage, to: stage.auxiliaryStorage)
        var profile = try load()
        profile.machineIdentifier = identifier
        profile.macAddress = macAddress
        try stage.save(profile)
        for number in 2...99 {
            let copy = MacMachineFiles(directory: parent.appendingPathComponent("Noodle Mac \(number).noodlemac", isDirectory: true))
            do {
                try stage.publish(to: copy)
                published = true
                copy.excludeFromBackup()
                return copy
            } catch MacMachineError.destinationExists { continue }
        }
        throw MacMachineError.destinationExists
    }

    /// Bytes on this Mac, not the guest disk's logical size. Blocks shared with a clone count here.
    static func allocatedBytes(_ url: URL) -> UInt64 {
        var info = stat()
        return stat(url.path, &info) == 0 ? UInt64(info.st_blocks) * 512 : 0
    }

    /// Bytes this file holds that no clone shares, which is what deleting it would free.
    static func privateBytes(_ url: URL) -> UInt64 {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 16)
        let result = buffer.withUnsafeMutableBytes {
            getattrlist(url.path, &list, $0.baseAddress, $0.count, UInt32(FSOPT_ATTR_CMN_EXTENDED))
        }
        guard result == 0 else { return 0 }
        return UInt64(max(0, buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }))
    }

    func uniqueBytes(of id: UUID) -> UInt64 {
        files(in: folder(of: id)).reduce(0) { $0 + Self.privateBytes($1) }
    }

    var allocatedBytes: UInt64 {
        [disk, auxiliaryStorage, savedState].reduce(0) { $0 + Self.allocatedBytes($1) }
    }
}
