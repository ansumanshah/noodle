import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    // MARK: mounts

    func sharedHostPath(_ p: String) throws -> String {
        guard p.hasPrefix("/") else { throw EngineError.invalid("bind source path must be absolute: \(p)") }
        return URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Noodle's own API socket or the conventional `/var/run/docker.sock` asks for the Docker API, as Docker Desktop reads it.
    /// `:ro` does not restrict the relayed API. Exact path matches only: `docker.sock/..` or a trailing slash is a plain bind.
    func isDockerSocketSource(_ src: String) -> Bool {
        guard src.hasPrefix("/"), !src.hasSuffix("/"), !src.split(separator: "/").contains("..") else { return false }
        if src == "/var/run/docker.sock" || src == "/run/docker.sock" { return true }
        let own = paths.socket.path
        return src == own || (try? sharedHostPath(src)) == (try? sharedHostPath(own))
    }

    /// Privileged containers bind only approved folders, and only while the workload VM booted with sharing on.
    /// Approvals are read from disk so a removed folder stops the next start; the switch is the one this daemon applied.
    func validateWorkloadBinds(_ c: ContainerRecord) throws {
        for m in c.guestMounts where m.kind == "bind" { try validateWorkloadBind(m.source) }
    }

    func validateWorkloadBind(_ path: String) throws {
        var check = VMSettings.load(paths: paths)
        check.workloadSharedFolders = settings.workloadSharedFolders
        if let refusal = check.workloadBindRefusal(path) { throw EngineError.invalid(refusal) }
    }

    /// Runner cache volumes are named `noodle-runner-cache-<owner>_<repo>` (RunnerCache.prefix in NoodleRunners).
    static let runnerCachePrefix = "noodle-runner-cache-"

    // shortcut: the relay carries no caller identity, so every runner cache is refused there, own repo included; the
    // runner launcher mounts a job's own cache over the user's socket. Upgrade when the relay tags its container.
    /// A container talking to Docker through the relayed socket (a CI job, a devcontainer) reaches the Mac only through
    /// folders the user approved, never another runner's cache and never the Mac's SSH agent.
    func relayRefusal(_ m: GuestMount) -> String? {
        switch m.kind {
        case "bind" where !VMSettings.load(paths: paths).approvesPath(m.source):
            return "\(m.source) is not a shared folder: containers that reach Docker through the socket inside the VM can only bind folders approved with noodle share add"
        case "volume" where m.source.hasPrefix(Self.runnerCachePrefix):
            return "volume \(m.source) is a GitHub runner cache: containers that reach Docker through the socket inside the VM cannot mount runner caches"
        case "agent":
            return "the Mac's SSH agent is not available to containers that reach Docker through the socket inside the VM"
        default: return nil
        }
    }

    func validateBindSource(_ path: String) throws {
        guard try sharedHostPath(path) == path, let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attributes[.type] as? FileAttributeType else {
            throw EngineError.invalid("bind source path does not exist: \(path)")
        }
        guard type == .typeDirectory || type == .typeRegular else {
            throw EngineError.invalid("bind source must be a regular file or directory: \(path)")
        }
        if type == .typeRegular && !VMSettings.load(paths: paths).approvesFile(path) {
            let folder = (path as NSString).deletingLastPathComponent
            throw EngineError.invalid("file bind requires an approved folder: the VM can only share whole folders, so containers would see everything next to \(path). To allow that, run: noodle share add \"\(folder)\" (or bind the folder itself with -v \(folder):/dir, which needs no approval)")
        }
    }

    /// The mount points and guest mounts a container request resolves to, in the order they were added.
    private struct MountPlan {
        var points: [MountPoint] = []
        var guest: [GuestMount] = []
        let workload: Bool
        let relayed: Bool

        func covered(_ target: String) -> Bool { points.contains { $0.Destination == target } }

        mutating func add(_ point: MountPoint, _ mount: GuestMount) {
            points.append(point)
            guest.append(mount)
        }
    }

    private struct VolumeFlags: OptionSet {
        let rawValue: Int
        static let anonymous = VolumeFlags(rawValue: 1)
        static let noCopy = VolumeFlags(rawValue: 2)
    }

    /// What a `--mount type=volume` entry asks of a volume that does not exist yet.
    private struct VolumeRequest { var options: [String: String] = [:]; var labels: [String: String] = [:] }

    func resolveMounts(hc: HostConfig, cfg: ContainerConfig, imageVolumes: [String], workload: Bool = false,
                       relayed: Bool = false) throws -> (points: [MountPoint], guest: [GuestMount]) {
        var plan = MountPlan(workload: workload, relayed: relayed)
        try addVolumesFrom(hc.VolumesFrom ?? [], &plan)
        for b in hc.Binds ?? [] { try addBindSpec(b, &plan) }
        for m in hc.Mounts ?? [] { try addMountSpec(m, &plan) }
        for (target, opts) in hc.Tmpfs ?? [:] {
            try addTmpfs(&plan, target, options: opts.split(separator: ",").map(String.init))
        }
        for target in Set((cfg.Volumes ?? [:]).keys).union(imageVolumes) where !plan.covered(target) {
            try addVolume(&plan, IDs.random64(), target, ro: false, flags: .anonymous)
        }
        let order = zip(plan.points, plan.guest).sorted { $0.0.Destination.split(separator: "/").count < $1.0.Destination.split(separator: "/").count }
        return (order.map(\.0), order.map(\.1))
    }

    private func refuseRelayed(_ m: GuestMount, _ plan: MountPlan) throws {
        if plan.relayed, let refusal = relayRefusal(m) { throw EngineError.invalid(refusal) }
    }

    private func bindPoint(_ source: String, _ destination: String, readOnly: Bool) -> MountPoint {
        var m = MountPoint()
        m.Type = "bind"; m.Source = source; m.Destination = destination
        m.RW = !readOnly; m.Mode = readOnly ? "ro" : ""; m.Propagation = "rprivate"
        return m
    }

    private func addBind(_ plan: inout MountPlan, _ src: String, _ dst: String, ro: Bool, create: Bool) throws {
        if src == SSHAgent.hostSource {
            try refuseRelayed(GuestMount(kind: "agent", source: src, target: dst), plan)
            plan.add(bindPoint(src, dst, readOnly: ro), GuestMount(kind: "agent", source: src, target: dst, readOnly: ro))
            return
        }
        if isDockerSocketSource(src) {
            plan.add(bindPoint(src, dst, readOnly: ro), GuestMount(kind: "docker", source: src, target: dst, readOnly: ro))
            return
        }
        var path = try sharedHostPath(src)
        // refuse before creating anything on the Mac
        if plan.workload { try validateWorkloadBind(path) }
        try refuseRelayed(GuestMount(kind: "bind", source: path, target: dst), plan)
        if !FileManager.default.fileExists(atPath: path) {
            if create {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                // A missing path resolves no symlinks; once it exists a symlinked parent resolves.
                path = try sharedHostPath(path)
                if plan.workload { try validateWorkloadBind(path) }
                try refuseRelayed(GuestMount(kind: "bind", source: path, target: dst), plan)
            } else { throw EngineError.invalid("invalid mount config for type \"bind\": bind source path does not exist: \(src)") }
        }
        try validateBindSource(path)
        plan.add(bindPoint(path, dst, readOnly: ro), GuestMount(kind: "bind", source: path, target: dst, readOnly: ro))
    }

    private func addVolume(_ plan: inout MountPlan, _ name: String, _ dst: String, ro: Bool, flags: VolumeFlags = [], subpath: String? = nil,
                           request: VolumeRequest = VolumeRequest()) throws {
        try Self.validateSubpath(subpath)
        try refuseRelayed(GuestMount(kind: "volume", source: name, target: dst), plan)
        try checkVolumeAvailable(name)
        let volume = try volumes[name] ?? newVolume(name, options: request.options, labels: request.labels,
                                                    anonymous: flags.contains(.anonymous), relayed: plan.relayed)
        var m = MountPoint(); m.Type = "volume"; m.Name = name; m.Source = "\(Self.volumeRoot)/\(name)/_data" + (subpath.map { "/" + $0 } ?? ""); m.Destination = dst
        m.Driver = "local"; m.RW = !ro; m.Mode = ro ? "ro" : "z"; m.Propagation = ""
        var g = GuestMount(kind: "volume", source: name, target: dst, readOnly: ro, noCopy: flags.contains(.noCopy), subpath: subpath)
        switch volume.mount() {
        case nil: break
        case .folder(let device, let readOnly):
            let path = try volumeFolder(name, device: device, subpath: subpath)
            g = GuestMount(kind: "bind", source: path, target: dst, readOnly: ro || readOnly)
            if plan.workload { try validateWorkloadBind(path) }
            // Asked again for a volume a job made: it could have put a link to another folder there since.
            if plan.relayed || volume.fromRelay == true, let refusal = relayRefusal(g) { throw EngineError.invalid(refusal) }
            try validateBindSource(path)
            // The Mac shares a read-only folder read-only, so nothing can be copied into it.
            if !g.readOnly, subpath == nil, !flags.contains(.noCopy) { g.seed = true }
            m.RW = !g.readOnly
        case .memory(let options):
            g.options = options
            if !flags.contains(.noCopy) { g.seed = true }
            g.noCopy = true
        }
        if volumes[name] == nil { addVolumeRecord(volume) }
        plan.add(m, g)
    }

    /// The Mac folder behind an `o=bind` volume. A subpath cannot leave it, also not through a link.
    private func volumeFolder(_ name: String, device: String, subpath: String?) throws -> String {
        let root = try sharedHostPath(device)
        let path = try subpath.map { try sharedHostPath(root + "/" + $0) } ?? root
        guard path == root || path.hasPrefix(root == "/" ? "/" : root + "/") else {
            throw EngineError.invalid("invalid subpath for volume \(name): it leads out of \(device)")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw EngineError.invalid("failed to mount local volume \(name): \(path): no such file or directory. Create the folder on your Mac first")
        }
        guard isDirectory.boolValue || subpath != nil else { throw EngineError.invalid("failed to mount local volume \(name): \(path): not a directory") }
        return path
    }

    /// Docker's defaults first; the guest lets a later option win, so `exec` lifts `noexec`.
    private func addTmpfs(_ plan: inout MountPlan, _ dst: String, options: [String]) throws {
        let all = ["noexec", "nosuid", "nodev"] + options
        var m = MountPoint(); m.Type = "tmpfs"; m.Source = ""; m.Destination = dst
        m.RW = all.last { ["ro", "rw"].contains($0) } != "ro"
        plan.add(m, GuestMount(kind: "tmpfs", target: dst, options: try TmpfsOptions.normalize(all)))
    }

    /// `--volumes-from`: the other container's mounts, minus any destination already taken.
    private func addVolumesFrom(_ specs: [String], _ plan: inout MountPlan) throws {
        for vf in specs {
            let parts = vf.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard (1...2).contains(parts.count), !parts[0].isEmpty,
                  parts.count == 1 || ["ro", "rw"].contains(parts[1]) else {
                throw EngineError.invalid("invalid volumes-from specification: '\(vf)'")
            }
            let src = try resolveContainerID(parts[0])
            let ro = parts.count == 2 && parts[1] == "ro"
            let source = try record(src)
            for (m, g) in zip(source.mounts, source.guestMounts) where !plan.covered(m.Destination) {
                try refuseRelayed(g, plan)
                var mm = m; if ro { mm.RW = false; mm.Mode = "ro" }
                var gg = g; if ro { gg.readOnly = true; if gg.kind == "bind" { gg.seed = nil } }
                plan.add(mm, gg)
            }
        }
    }

    /// One `-v` / `HostConfig.Binds` entry.
    private func addBindSpec(_ b: String, _ plan: inout MountPlan) throws {
        let parts = b.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: try addVolume(&plan, IDs.random64(), parts[0], ro: false, flags: .anonymous)
        case 2, 3:
            let opts = parts.count == 3 ? parts[2].split(separator: ",").map(String.init) : []
            let ro = opts.contains("ro")
            if parts[0].hasPrefix("/") || parts[0].hasPrefix("~") || parts[0].hasPrefix(".") {
                try addBind(&plan, parts[0], parts[1], ro: ro, create: true)
            } else {
                guard !parts[0].isEmpty else { throw EngineError.invalid("invalid volume specification: '\(b)'") }
                try addVolume(&plan, parts[0], parts[1], ro: ro, flags: opts.contains("nocopy") ? .noCopy : [])
            }
        default: throw EngineError.invalid("invalid volume specification: '\(b)'")
        }
    }

    /// One `--mount` / `HostConfig.Mounts` entry.
    private func addMountSpec(_ m: MountConfig, _ plan: inout MountPlan) throws {
        guard m.Target.hasPrefix("/") else { throw EngineError.invalid("invalid mount config: mount path must be absolute: \(m.Target)") }
        switch m.`Type` {
        case "bind": try addBind(&plan, m.Source, m.Target, ro: m.ReadOnly, create: m.BindOptions?.CreateMountpoint ?? false)
        case "volume":
            let noCopy: VolumeFlags = m.VolumeOptions?.NoCopy ?? false ? .noCopy : []
            let subpath = m.VolumeOptions?.Subpath.flatMap { $0.isEmpty ? nil : $0 }
            let driver = m.VolumeOptions?.DriverConfig
            if let d = driver?.Name, !d.isEmpty, d != "local" { throw EngineError.invalid("volume driver \(d) not found") }
            let request = VolumeRequest(options: driver?.Options ?? [:], labels: m.VolumeOptions?.Labels ?? [:])
            if m.Source.isEmpty {
                try addVolume(&plan, IDs.random64(), m.Target, ro: m.ReadOnly, flags: noCopy.union(.anonymous), subpath: subpath, request: request)
            } else { try addVolume(&plan, m.Source, m.Target, ro: m.ReadOnly, flags: noCopy, subpath: subpath, request: request) }
        case "tmpfs":
            let size = m.TmpfsOptions?.SizeBytes ?? 0
            guard size >= 0 else { throw EngineError.invalid("tmpfs size must not be negative") }
            var options = size > 0 ? ["size=\(size)"] : []
            if let mode = m.TmpfsOptions?.Mode, mode > 0 { options.append("mode=" + String(mode, radix: 8)) }
            options += (m.TmpfsOptions?.Options ?? []).map { $0.joined(separator: "=") }
            if m.ReadOnly { options.append("ro") }
            try addTmpfs(&plan, m.Target, options: options)
        default: throw EngineError.invalid("mount type unknown: \(m.`Type`)")
        }
    }

    /// A volume subpath is a relative folder inside the volume: no leading `/`, no `..` step, no NUL.
    /// Symlinks inside the volume are checked in the guest, where the files are.
    static func validateSubpath(_ subpath: String?) throws {
        guard let subpath else { return }
        guard !subpath.hasPrefix("/"), !subpath.contains("\0"), !subpath.split(separator: "/").contains("..") else {
            throw EngineError.invalid("invalid mount config for type \"volume\": invalid subpath: \(subpath)")
        }
    }

    static func parseSize(_ s: String) throws -> Int64 {
        var number = s.lowercased()
        if number.hasSuffix("b") { number.removeLast() }
        let mult: Int64
        switch number.last {
        case "k": mult = 1 << 10; number.removeLast()
        case "m": mult = 1 << 20; number.removeLast()
        case "g": mult = 1 << 30; number.removeLast()
        default: mult = 1
        }
        guard !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int64(number) else {
            throw EngineError.invalid("invalid tmpfs size: '\(s)'")
        }
        let (bytes, overflow) = value.multipliedReportingOverflow(by: mult)
        guard !overflow else { throw EngineError.invalid("tmpfs size is too large: '\(s)'") }
        return bytes
    }
}
