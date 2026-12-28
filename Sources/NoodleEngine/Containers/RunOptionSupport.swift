import Foundation
import NoodleCore

/// Run and Compose options Noodle cannot follow. Each one is refused by name before anything is created, or, where Docker itself
/// goes on without the option on a cgroup v2 host, reported as a warning.
extension Engine {
    /// Values that ask for what every container gets anyway are accepted: tools send them back from `docker inspect`, and
    /// `noodle import podman` sends Podman's names for them (`private` hostname, runtime `oci`).
    static func refuseUnsupportedNamespaces(_ hc: HostConfig) throws {
        switch hc.PidMode {
        case "", "private": break
        case "host":
            throw EngineError.invalid("--pid=host is not supported: containers run in a Linux VM, so the host's processes would be the VM's, not your Mac's. Remove it; the container then sees its own processes. To share another container's use --pid=container:NAME")
        case let mode where mode.hasPrefix("container:") && mode != "container:": break
        default: throw EngineError.invalid("invalid PID mode: \(hc.PidMode)")
        }
        if !["", "private", "shareable"].contains(hc.IpcMode) {
            throw EngineError.invalid("--ipc=\(hc.IpcMode) is not supported: every container has its own shared memory. Remove it. For a larger /dev/shm use --shm-size (shm_size in Compose)")
        }
        if !["", "private"].contains(hc.UTSMode) {
            throw EngineError.invalid("--uts=\(hc.UTSMode) is not supported: every container has its own hostname. Remove it, and use --hostname to choose the name")
        }
        // User namespaces are never remapped, which is what `host` asks for.
        if !["", "host"].contains(hc.UsernsMode) { throw EngineError.invalid("--userns=\(hc.UsernsMode) is not supported: user IDs are not remapped. Remove it; root in the container is root in the Linux VM, not on your Mac") }
        if !["", "private"].contains(hc.CgroupnsMode) {
            throw EngineError.invalid("--cgroupns=\(hc.CgroupnsMode) is not supported: every container has its own cgroup namespace. Remove it; the container then sees only its own limits")
        }
    }

    static func refuseUnsupportedResources(_ hc: HostConfig) throws {
        if !["", "runc", "io.containerd.runc.v2", "oci", "crun"].contains(hc.Runtime) {
            throw EngineError.invalid("unknown or invalid runtime name: \(hc.Runtime). Noodle runs every container itself; leave out --runtime")
        }
        if !["", "default"].contains(hc.Isolation) { throw EngineError.invalid("--isolation=\(hc.Isolation) is not supported: it is for Windows containers. Remove it; nothing changes") }
        if !["", "local"].contains(hc.VolumeDriver) {
            throw EngineError.invalid("--volume-driver \(hc.VolumeDriver) is not supported: Noodle has no volume plugins, only the local driver. Remove it; volumes are then kept on the Linux disk")
        }
        if let option = hc.StorageOpt?.keys.min() {
            throw EngineError.invalid("--storage-opt \(option) is not supported: containers share the space of the Linux disk. Remove it; the container can then use what is free there")
        }
        if !(-1000...1000).contains(hc.OomScoreAdj) {
            throw EngineError.invalid("Invalid value \(hc.OomScoreAdj), range for oom score adj is [-1000, 1000]")
        }
        if let rule = hc.DeviceCgroupRules?.first {
            throw EngineError.invalid("--device-cgroup-rule \"\(rule)\" is not supported: devices of your Mac cannot be passed into the Linux VM. Remove it; the container runs without the device")
        }
        let throttles = [("--device-read-bps", hc.BlkioDeviceReadBps), ("--device-write-bps", hc.BlkioDeviceWriteBps),
                         ("--device-read-iops", hc.BlkioDeviceReadIOps), ("--device-write-iops", hc.BlkioDeviceWriteIOps),
                         ("--blkio-weight-device", hc.BlkioWeightDevice)]
        if let flag = throttles.first(where: { $0.1?.isEmpty == false })?.0 {
            throw EngineError.invalid("\(flag) is not supported: containers share one virtual disk. Remove it; the container then reads and writes at full speed")
        }
        try refuseRealtimeCPU(period: hc.CpuRealtimePeriod, runtime: hc.CpuRealtimeRuntime)
    }

    static func refuseRealtimeCPU(period: Int64, runtime: Int64) throws {
        guard period == 0, runtime == 0 else {
            throw EngineError.invalid("--cpu-rt-period and --cpu-rt-runtime are not supported: the Linux kernel has no real-time group scheduling. Remove them, and use --cpus or --cpu-shares to divide the CPU")
        }
    }

    /// The third part of `-v FROM:TO:ro,z`. A misspelled `ro` would otherwise give a writable folder.
    static func validateBindModes(_ modes: [String]) throws {
        // Podman writes the last four into every mount it reports. Consistency and SELinux words have nothing to change here.
        let known: Set<String> = ["ro", "rw", "z", "Z", "nocopy", "consistent", "cached", "delegated", "private", "rprivate", "shared", "rshared",
                                  "slave", "rslave", "bind", "rbind", "nosuid", "nodev"]
        if let unknown = modes.first(where: { !known.contains($0) }) { throw EngineError.invalid("invalid mode: \(unknown). After the second colon of -v use ro for read-only, or nothing for writable") }
    }

    static func refuseUnsupportedSecurity(_ hc: HostConfig) throws {
        for option in hc.SecurityOpt ?? [] {
            let separator = option.contains("=") ? "=" : ":"
            let parts = option.components(separatedBy: separator)
            let name = parts[0], value = parts.dropFirst().joined(separator: separator)
            switch name {
            case "no-new-privileges" where ["", "true", "false"].contains(value): break
            case "seccomp" where ["unconfined", "builtin"].contains(value): break
            case "seccomp":
                throw EngineError.invalid("a custom --security-opt seccomp profile is not supported: use the default profile, or seccomp=unconfined to turn it off")
            // Nothing to turn off, and Docker ignores SELinux labels on a host without SELinux.
            case "label": break
            case "apparmor" where ["unconfined", "docker-default", ""].contains(value): break
            case "apparmor": throw EngineError.invalid("--security-opt apparmor=\(value) is not supported: the Linux kernel has no AppArmor. Remove it; the default seccomp profile and capabilities still apply")
            default: throw EngineError.invalid("invalid --security-opt: \"\(option)\"")
            }
        }
        if hc.Privileged { return }  // nothing is masked there
        // `--security-opt systempaths=unconfined` arrives as empty lists.
        if hc.MaskedPaths.map({ !$0.contains("/proc/kcore") }) ?? false || hc.ReadonlyPaths.map({ !$0.contains("/proc/sys") }) ?? false {
            throw EngineError.invalid("--security-opt systempaths=unconfined is not supported: /proc and /sys stay protected. Remove it, or use --privileged if the container needs them")
        }
    }

    static let weightDiscarded = "Your kernel does not support Block I/O weight or the cgroup is not mounted. Weight discarded."

    /// Docker's own words on a host with cgroup v2 and no I/O weights, which is what the Linux VM is.
    static func discardedOptionWarnings(_ hc: HostConfig) -> [String] {
        var warnings: [String] = []
        if hc.BlkioWeight != 0 { warnings.append(weightDiscarded) }
        if let swappiness = hc.MemorySwappiness, swappiness != -1 {
            warnings.append("Your kernel does not support memory swappiness capabilities or the cgroup is not mounted. Memory swappiness discarded.")
        }
        if hc.CpuCount != 0 || hc.CpuPercent != 0 { warnings.append("cpu_count and cpu_percent are for Windows containers and were discarded. To limit CPU use --cpus (cpus in Compose).") }
        if hc.OomKillDisable == true { warnings.append("Your kernel does not support OomKillDisable. OomKillDisable discarded.") }
        let shared = (hc.Binds ?? []).flatMap { $0.split(separator: ":").dropFirst(2).joined().split(separator: ",").map(String.init) }
            + (hc.Mounts ?? []).compactMap { $0.BindOptions?.Propagation }
        if let mode = shared.first(where: { ["shared", "rshared", "slave", "rslave"].contains($0) }) {
            warnings.append("Mount propagation \(mode) is not available: mounts made later on the Mac or in the container stay where they were made.")
        }
        if !["", "json-file", "local", "none"].contains(hc.LogConfig.Type) {
            warnings.append("The \(hc.LogConfig.Type) log driver is not available, so nothing is sent to it. The logs are kept here: docker logs shows them.")
        }
        return warnings
    }

    /// The container whose processes `--pid container:NAME` shows.
    func pidOwner(_ hc: HostConfig) throws -> String? {
        guard hc.PidMode.hasPrefix("container:") else { return nil }
        return try resolveContainerID(String(hc.PidMode.dropFirst(10)))
    }

    /// An egress policy lives in the container's network, and a container that joins could change or bypass it. Checked at create
    /// and at start only, so the logs and files of a container made by an earlier version can still be read.
    func refuseJoiningPolicy(_ c: ContainerRecord) throws {
        // Among another container's processes, whoever joins that one would reach this one too.
        if c.config.Labels?[GuestEgressRule.label] != nil, c.hostConfig.PidMode.hasPrefix("container:") {
            throw EngineError.invalid("\(GuestEgressRule.label) cannot be combined with --pid \(c.hostConfig.PidMode)")
        }
        for mode in [c.primaryNetwork, c.hostConfig.PidMode] where mode.hasPrefix("container:") {
            guard let id = try? resolveContainerID(String(mode.dropFirst(10))), let owner = containers[id] else { continue }
            if owner.config.Labels?[GuestEgressRule.label] != nil { throw EngineError.invalid(GuestEgressRule.joinRefusal(owner.name)) }
        }
    }

    func checkPidOwner(_ c: ContainerRecord) throws {
        guard let id = try pidOwner(c.hostConfig), let owner = containers[id] else { return }
        guard Self.usesWorkload(owner) == Self.usesWorkload(c) else {
            throw EngineError.invalid("the processes of container \(owner.name) cannot be shared: privileged or unconfined containers and ordinary containers run in different VMs")
        }
    }
}
