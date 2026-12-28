import Darwin

/// Notices that a disk went away, even when it is back with the same path, device number and inodes: a share of a
/// folder made before that answers only with errors.
///
/// One descriptor per disk. `O_EVTONLY` does not keep the disk from being ejected, and once the disk is gone the
/// descriptor stays dead whatever is plugged in later. Not thread-safe: `VirtualMachineHost` uses it on its queue.
public struct MountedDisks {
    private var handles: [dev_t: Int32] = [:]
    public init() {}

    /// Starts watching the disk `path` is on and returns its device number, 0 when nothing is there.
    public mutating func watch(_ path: String) -> dev_t {
        var info = stat()
        guard stat(path, &info) == 0 else { return 0 }
        if handles[info.st_dev] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            if fd >= 0 { handles[info.st_dev] = fd }
        }
        return info.st_dev
    }

    /// Watched disks that went away since the last call.
    public mutating func takeGone() -> Set<dev_t> {
        var info = stat()
        let gone = handles.filter { fstat($0.value, &info) != 0 }
        for (device, fd) in gone { close(fd); handles[device] = nil }
        return Set(gone.keys)
    }

    public mutating func removeAll() {
        for fd in handles.values { close(fd) }
        handles.removeAll()
    }
}
