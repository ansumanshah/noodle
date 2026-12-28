import Foundation
import Virtualization
import NoodleCore
import os

extension VirtualMachineHost {
    /// Register only this container's requested directories on the VM queue.
    public func setHostShares(containerID: String, mounts: [GuestMount]) async throws -> [GuestMount] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                do {
                    guard let device = vm?.directorySharingDevices.compactMap({ $0 as? VZVirtioFileSystemDevice }).first(where: { $0.tag == "host" }) else {
                        throw VMError.notRunning
                    }
                    guard containerID.range(of: "^[a-f0-9]+$", options: .regularExpression) != nil else { throw VMError.invalidConfiguration("invalid container ID") }
                    retainedShares.retire(disks: disks.takeGone())
                    var mapped = mounts
                    var entries: [String: HostShareTable.Entry] = [:]
                    for i in mapped.indices where mapped[i].kind == "bind" {
                        let path = URL(fileURLWithPath: mapped[i].source).standardizedFileURL.resolvingSymlinksInPath()
                        let type = (try? FileManager.default.attributesOfItem(atPath: path.path)[.type]) as? FileAttributeType
                        guard mapped[i].source.hasPrefix("/"), path.path == mapped[i].source,
                              type == .typeDirectory || type == .typeRegular else {
                            throw VMError.invalidConfiguration("bind source must be an existing regular file or directory: \(mapped[i].source)")
                        }
                        let isDirectory = type == .typeDirectory
                        let root = isDirectory ? path : path.deletingLastPathComponent()
                        let id = HostShareKey.id(of: root.path) ?? .init(inode: 0)
                        let key = retainedShares.key(for: root.path, id: id, readOnly: mapped[i].readOnly)
                        entries[key] = .init(path: root.path, readOnly: mapped[i].readOnly, id: id,
                                              fileID: HostShareKey.fileIDPath(of: root.path), device: disks.watch(root.path))
                        mapped[i].source = "/mnt/host/" + key + (isDirectory ? "" : "/" + path.lastPathComponent)
                    }
                    hostShares[containerID] = entries
                    retainedShares.add(entries)
                    let placeholders = config.consoleLog.deletingLastPathComponent().appendingPathComponent("empty-shares").path
                    if shareObjects.isEmpty {   // first share of this VM: drop what earlier ones left. rmdir keeps a folder with files in it.
                        for name in (try? FileManager.default.contentsOfDirectory(atPath: placeholders)) ?? [] { rmdir(placeholders + "/" + name) }
                    }
                    let live = retainedShares.resolve(placeholders: placeholders, inUse: Set(hostShares.values.flatMap(\.keys)),
                                                      idOf: HostShareKey.id(of:))
                    for entry in live.values where entry.path.hasPrefix(placeholders + "/") {
                        try FileManager.default.createDirectory(atPath: entry.path, withIntermediateDirectories: true)
                    }
                    let changed = live.filter { shareObjects[$0.key]?.entry != $0.value }
                    for (key, entry) in changed {
                        shareObjects[key] = (entry, VZSharedDirectory(url: URL(fileURLWithPath: entry.sharedPath), readOnly: entry.readOnly))
                    }
                    // Sent only on a change: a folder bound both read-only and writable is listed twice, see `HostShareTable`.
                    if !changed.isEmpty {
                        device.share = VZMultipleDirectoryShare(directories: shareObjects.mapValues(\.directory))
                    }
                    cont.resume(returning: mapped)
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    /// The container no longer uses its shares. They stay registered until the VM stops (see `retainedShares`);
    /// only containers whose spec names a key can mount it.
    public func removeHostShares(containerID: String) async {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                hostShares[containerID] = nil
                cont.resume()
            }
        }
    }
}
