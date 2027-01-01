import Foundation
import Observation
import Virtualization

/// One local guest. The app owns the VZ instance while it is running, even when its display is hidden.
/// VZVirtualMachine(configuration:) calls its delegate on the main queue.
@MainActor @Observable
final class MacMachineStore: NSObject, @preconcurrency VZVirtualMachineDelegate {
    enum Operation: Equatable {
        case installing, starting, forceStopping, suspending, snapshotting, restoring, duplicating
    }

    struct SnapshotRow: Identifiable, Equatable, Sendable {
        let snapshot: MacMachineSnapshot
        let uniqueBytes: UInt64
        var id: UUID { snapshot.id }
    }

    private let locationFile: URL
    @ObservationIgnored private var diskLock: FileHandle?
    @ObservationIgnored private var configuration: VZVirtualMachineConfiguration?
    @ObservationIgnored private var warnedNoUndo = false
    @ObservationIgnored private var usageTask: Task<Void, Never>?
    @ObservationIgnored private var windowVisible = false
    @ObservationIgnored private var checkedLocation = false
    private(set) var files: MacMachineFiles?
    private(set) var profile: MacMachineProfile?
    private(set) var machine: VZVirtualMachine?
    private(set) var operation: Operation?
    private(set) var installationProgress: Progress?
    private(set) var shutdownRequested = false
    private(set) var usage: MacMachineUsageSampler.Usage?
    private(set) var snapshots: [SnapshotRow] = []
    private(set) var allocatedBytes: UInt64 = 0
    private(set) var hasSavedState = false
    /// The restore image just installed from, until it's deleted or kept.
    private(set) var installedImage: URL?
    var error: String?

    init(home: URL) { locationFile = home.appendingPathComponent("macos-machine-location.json") }

    var isActive: Bool { operation != nil || machine != nil }
    var isRunning: Bool { operation == nil && machine != nil && !shutdownRequested }
    var statusText: String {
        switch operation {
        case .installing: String(localized: "Installing")
        case .starting: String(localized: "Starting")
        case .forceStopping: String(localized: "Stopping")
        case .suspending: String(localized: "Suspending")
        case .snapshotting: String(localized: "Saving snapshot")
        case .restoring: String(localized: "Restoring")
        case .duplicating: String(localized: "Duplicating")
        case nil: idleStatusText
        }
    }
    private var idleStatusText: String {
        if machine != nil {
            return shutdownRequested ? String(localized: "Shutdown requested") : String(localized: "Running")
        }
        if profile != nil { return hasSavedState ? String(localized: "Suspended") : String(localized: "Off") }
        if files != nil { return error == nil ? String(localized: "Saved") : String(localized: "Unavailable") }
        return String(localized: "Not set up")
    }

    func setWindowVisible(_ visible: Bool) {
        guard windowVisible != visible else { return }
        windowVisible = visible
        if visible, !checkedLocation {
            checkedLocation = true
            files = try? savedFiles()
        }
        updateUsageSampling()
    }

    private func updateUsageSampling() {
        usageTask?.cancel()
        usageTask = nil
        usage = nil
        guard windowVisible, machine != nil, operation != .starting, let disk = files?.disk else { return }
        usageTask = Task { [weak self] in
            let sampler = MacMachineUsageSampler(disk: disk)
            await poll(every: .seconds(2), tolerance: .milliseconds(250)) {
                let next = await sampler.sample()
                guard !Task.isCancelled else { return }
                if self?.usage != next { self?.usage = next }
            }
        }
    }

    func reload() {
        guard !isActive else { return }
        checkedLocation = true
        files = nil
        profile = nil
        error = nil
        snapshots = []
        defer { Task { await refreshStorage() } }
        do {
            guard let files = try savedFiles() else { return }
            self.files = files
            profile = try files.load()
        } catch {
            self.error = String(localized: "Couldn’t open the saved macOS machine. Reconnect its drive or choose Open Existing. \(error.localizedDescription)")
        }
    }

    private func savedFiles() throws -> MacMachineFiles? {
        guard FileManager.default.fileExists(atPath: locationFile.path) else { return nil }
        let directory = try JSONDecoder().decode(URL.self, from: Data(contentsOf: locationFile))
        return MacMachineFiles(directory: directory)
    }

    func openExisting(_ directory: URL) {
        guard !isActive else { return }
        error = nil
        do {
            try select(MacMachineFiles(directory: directory))
        } catch { self.error = error.localizedDescription }
    }

    private func select(_ files: MacMachineFiles) throws {
        let profile = try files.load()
        files.excludeFromBackup()
        try FileManager.default.createDirectory(at: locationFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(files.directory).write(to: locationFile, options: .atomic)
        self.files = files
        self.profile = profile
        snapshots = []
        Task { await refreshStorage() }
    }

    /// Reads sizes and the snapshot list off the main actor.
    func refreshStorage() async {
        guard let files, profile != nil else { return }
        let (rows, bytes, state) = await Task.detached {
            (files.snapshots().map { SnapshotRow(snapshot: $0, uniqueBytes: files.uniqueBytes(of: $0.id)) },
             files.allocatedBytes, FileManager.default.fileExists(atPath: files.savedState.path))
        }.value
        guard self.files == files else { return }
        snapshots = rows
        allocatedBytes = bytes
        hasSavedState = state
    }

    static func appleRestoreImageURL() async throws -> URL {
        guard VZVirtualMachine.isSupported else { throw MacMachineError.unsupportedHost }
        let image = try await VZMacOSRestoreImage.latestSupported
        guard image.url.scheme == "https" else { throw MacMachineError.invalidDownloadURL }
        return image.url
    }

    func install(from restoreImage: URL, in parent: URL) async {
        guard !isActive, profile == nil else { return }
        error = nil
        operation = .installing
        defer { installationProgress = nil; operation = nil }

        let imageAccess = restoreImage.startAccessingSecurityScopedResource()
        let parentAccess = parent.startAccessingSecurityScopedResource()
        defer {
            if imageAccess { restoreImage.stopAccessingSecurityScopedResource() }
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
        }
        do {
            guard VZVirtualMachine.isSupported else { throw MacMachineError.unsupportedHost }
            let destination = MacMachineFiles(directory: parent.appendingPathComponent(MacMachineFiles.folderName, isDirectory: true))
            guard !FileManager.default.fileExists(atPath: destination.directory.path) else { throw MacMachineError.destinationExists }
            let free = try parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            guard let free, UInt64(max(0, free)) >= MacMachineFiles.minimumFreeSpace else { throw MacMachineError.insufficientStorage }
            let image = try await VZMacOSRestoreImage.image(from: restoreImage)
            guard let requirements = image.mostFeaturefulSupportedConfiguration else { throw MacMachineError.unsupportedImage }
            let memory = max(4 * MacMachineFiles.gib, requirements.minimumSupportedMemorySize)
            let staging = try MacMachineFiles.stage(in: parent)
            var published = false
            defer { if !published { try? FileManager.default.removeItem(at: staging.directory) } }
            let profile = MacMachineProfile(
                osVersion: "\(image.operatingSystemVersion.majorVersion).\(image.operatingSystemVersion.minorVersion).\(image.operatingSystemVersion.patchVersion)",
                osBuild: image.buildVersion, cpus: max(4, requirements.minimumSupportedCPUCount), memory: memory,
                hardwareModel: requirements.hardwareModel.dataRepresentation,
                machineIdentifier: VZMacMachineIdentifier().dataRepresentation,
                macAddress: VZMACAddress.randomLocallyAdministered().string
            )
            try await installImage(restoreImage, on: staging, profile: profile, hardware: requirements.hardwareModel)
            try staging.save(profile)
            try staging.publish(to: destination)
            published = true
            installedImage = restoreImage
            do {
                try select(destination)
            } catch {
                self.files = destination
                self.profile = profile
                self.error = String(localized: "Installed macOS. Noodle couldn’t save its location. To reopen it later, choose \(destination.directory.path).")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func installImage(_ url: URL, on files: MacMachineFiles, profile: MacMachineProfile, hardware: VZMacHardwareModel) async throws {
        try files.createDisk()
        _ = try VZMacAuxiliaryStorage(creatingStorageAt: files.auxiliaryStorage, hardwareModel: hardware, options: [])
        files.excludeFromBackup()
        let vm = VZVirtualMachine(configuration: try MacMachineConfiguration.make(files: files, profile: profile))
        let installer = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: url)
        installationProgress = installer.progress
        try await installer.install()
    }

    func keepRestoreImage() { installedImage = nil }

    func deleteRestoreImage() {
        guard let installedImage else { return }
        let access = installedImage.startAccessingSecurityScopedResource()
        defer { if access { installedImage.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.removeItem(at: installedImage)
            self.installedImage = nil
        } catch { self.error = error.localizedDescription }
    }

    /// Resumes a suspended guest, otherwise boots it. Either way the machine as it is now is kept for Undo Last Run.
    func start() async {
        guard !isActive, let files, profile != nil else { return }
        error = nil
        operation = .starting
        defer { operation = nil; updateUsageSampling(); Task { await refreshStorage() } }
        do {
            guard VZVirtualMachine.isSupported else { throw MacMachineError.unsupportedHost }
            let lock = try files.lock()
            var profile = try files.load()
            files.excludeFromBackup()
            if profile.macAddress == nil {
                profile.macAddress = VZMACAddress.randomLocallyAdministered().string
                try files.save(profile)
            }
            var undo: String?
            do {
                try files.requireAPFS()
                undo = await Task.detached { () -> String? in
                    do {
                        try files.commitSnapshot(files.draftSnapshot(), automatic: true)
                        return nil
                    } catch { return error.localizedDescription }
                }.value
            } catch {
                if !warnedNoUndo { undo = error.localizedDescription }
                warnedNoUndo = true
            }
            let vm = try makeMachine(files: files, profile: profile)
            vm.delegate = self
            diskLock = lock
            self.profile = profile
            machine = vm
            var notice = undo.map { String(localized: "macOS started without an undo point. \($0)") }
            if FileManager.default.fileExists(atPath: files.savedState.path) {
                do {
                    try await vm.restoreMachineStateFrom(url: files.savedState)
                    // The disk moves on once the guest runs, so this state must never be loaded again.
                    try FileManager.default.removeItem(at: files.savedState)
                    try await vm.resume()
                    error = notice
                    return
                } catch let resumeError {
                    guard FileManager.default.fileExists(atPath: files.savedState.path) else { throw resumeError }
                    try FileManager.default.removeItem(at: files.savedState)
                    notice = String(localized: "Couldn’t resume the saved state, so macOS is starting fresh. \(resumeError.localizedDescription)")
                    let fresh = try makeMachine(files: files, profile: profile)
                    fresh.delegate = self
                    machine = fresh
                    try await fresh.start()
                    error = notice
                    return
                }
            }
            try await vm.start()
            error = notice
        } catch {
            if let machine { didStop(machine) }
            self.error = error.localizedDescription
        }
    }

    private func canSaveState() -> Bool {
        do {
            try configuration?.validateSaveRestoreSupport()
            return true
        } catch {
            self.error = String(localized: "Suspend unavailable. \(error.localizedDescription)")
            return false
        }
    }

    /// Keeps the configuration, to ask it later whether this guest can be saved.
    private func makeMachine(files: MacMachineFiles, profile: MacMachineProfile) throws -> VZVirtualMachine {
        let config = try MacMachineConfiguration.make(files: files, profile: profile)
        configuration = config
        return VZVirtualMachine(configuration: config)
    }

    /// Saves the running guest to disk and powers it off. The next start picks up where it was.
    func suspend() async {
        guard operation == nil, let files, let vm = machine else { return }
        error = nil
        guard canSaveState() else { return }
        operation = .suspending
        defer { operation = nil; Task { await refreshStorage() } }
        let partial = files.directory.appendingPathComponent(".saving-state")
        do {
            try? FileManager.default.removeItem(at: partial)
            try await vm.pause()
            try await vm.saveMachineStateTo(url: partial)
            try? FileManager.default.removeItem(at: files.savedState)
            try FileManager.default.moveItem(at: partial, to: files.savedState)
            files.excludeFromBackup()
        } catch {
            try? FileManager.default.removeItem(at: partial)
            if vm.state == .paused { try? await vm.resume() }
            self.error = String(localized: "Couldn’t suspend macOS. \(error.localizedDescription)")
            return
        }
        do {
            try await vm.stop()
            didStop(vm)
        } catch {
            // Still running or paused, so the state just written would go stale.
            try? FileManager.default.removeItem(at: files.savedState)
            try? await vm.resume()
            self.error = error.localizedDescription
        }
    }

    /// A running guest is paused, its state saved, the disks cloned, and then it carries on.
    func takeSnapshot() async {
        guard operation == nil, let files, profile != nil else { return }
        error = nil
        operation = .snapshotting
        defer { operation = nil; Task { await refreshStorage() } }
        let vm = machine
        if vm != nil, !canSaveState() {
            operation = nil
            return
        }
        do {
            let lock = vm == nil ? try files.lock() : nil
            defer { try? lock?.close() }
            let draft = try files.draftSnapshot()
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: draft) } }
            if let vm {
                try await vm.pause()
                do {
                    try await vm.saveMachineStateTo(url: draft.appendingPathComponent(files.savedState.lastPathComponent))
                    try await Task.detached { _ = try files.commitSnapshot(draft) }.value
                } catch {
                    if vm.state == .paused { try? await vm.resume() }
                    throw error
                }
                committed = true
                if vm.state == .paused { try await vm.resume() }
            } else {
                try await Task.detached { _ = try files.commitSnapshot(draft) }.value
                committed = true
            }
        } catch { self.error = String(localized: "Couldn’t take the snapshot. \(error.localizedDescription)") }
    }

    /// Rolls the machine back. A running guest is cut off first, and resumes if the snapshot holds its state.
    func restore(_ snapshot: MacMachineSnapshot) async {
        guard operation == nil, let files, profile != nil else { return }
        error = nil
        operation = .restoring
        let wasRunning = machine != nil
        do {
            try files.requireAPFS()
            if let vm = machine {
                try await vm.stop()
                didStop(vm)
            }
            let lock = try files.lock()
            defer { try? lock.close() }
            try await Task.detached { try files.restore(snapshot.id) }.value
            profile = try files.load()
        } catch {
            operation = nil
            self.error = String(localized: "Couldn’t restore the snapshot. \(error.localizedDescription)")
            await refreshStorage()
            return
        }
        operation = nil
        await refreshStorage()
        if wasRunning, snapshot.hasState { await start() }
    }

    func deleteSnapshot(_ id: UUID) async {
        guard operation == nil, let files else { return }
        do { try await Task.detached { try files.delete(id) }.value }
        catch { self.error = error.localizedDescription }
        await refreshStorage()
    }

    /// Clones a machine that is off and selects the copy.
    func duplicate() async {
        guard !isActive, let files, profile != nil else { return }
        error = nil
        operation = .duplicating
        defer { operation = nil }
        do {
            let lock = try files.lock()
            defer { try? lock.close() }
            let identifier = VZMacMachineIdentifier().dataRepresentation
            let address = VZMACAddress.randomLocallyAdministered().string
            let copy = try await Task.detached { try files.duplicate(identifier: identifier, macAddress: address) }.value
            try select(copy)
        } catch { self.error = String(localized: "Couldn’t duplicate the machine. \(error.localizedDescription)") }
    }

    /// Fixed data for `--demo`, so the controls can be shown without a guest.
    func showDemo() {
        files = MacMachineFiles(directory: URL(fileURLWithPath: "/Volumes/Data/Noodle Mac.noodlemac", isDirectory: true))
        profile = MacMachineProfile(osVersion: "27.2.1", osBuild: "26B131", cpus: 4, memory: 4 * MacMachineFiles.gib,
                                    hardwareModel: Data(), machineIdentifier: Data())
        allocatedBytes = 27 * MacMachineFiles.gib
        let now = Date()
        let rows: [(String, TimeInterval, Bool, Bool, UInt64)] = [
            ("Before last run", -900, true, false, 210), ("Snapshot 2", -86_400, false, true, 4_600),
            ("Snapshot 1", -260_000, false, false, 1_300),
        ]
        snapshots = rows.map { name, age, automatic, state, mib in
            SnapshotRow(snapshot: MacMachineSnapshot(id: UUID(), name: name, date: now.addingTimeInterval(age),
                                                     automatic: automatic, hasState: state), uniqueBytes: mib << 20)
        }
    }

    func requestShutdown() {
        guard operation == nil, let machine else { return }
        do {
            try machine.requestStop()
            shutdownRequested = self.machine === machine
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func forceStop() async {
        guard operation == nil, let vm = machine else { return }
        operation = .forceStopping
        defer { operation = nil }
        do {
            try await vm.stop()
            didStop(vm)
        } catch { self.error = error.localizedDescription }
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) { didStop(virtualMachine) }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) {
        didStop(virtualMachine)
        self.error = error.localizedDescription
    }

    private func didStop(_ vm: VZVirtualMachine) {
        guard machine === vm else { return }
        machine = nil
        configuration = nil
        diskLock = nil
        shutdownRequested = false
        updateUsageSampling()
        Task { await refreshStorage() }
    }
}
