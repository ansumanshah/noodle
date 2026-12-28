import Darwin
import Foundation

extension MachineSnapshots {
    private static let staging = ".clone-"

    /// A second machine beside this one, sharing every block until either changes. Snapshots stay behind.
    /// It is built under a name `machine list` ignores and published with one rename.
    func cloneMachine(as config: MachineConfig, from snapshot: String?) throws {
        try requireAPFS()
        try requireRoom()
        let source = try snapshot.map { try disk(of: $0) } ?? disk
        let machines = machine.deletingLastPathComponent()
        // One clone at a time, so every staging folder found here is a leftover.
        let lock = open(machines.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0 else { throw Self.failure("cannot open \(machines.path)") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw Self.failure("cannot lock \(machines.path)") }
        let manager = FileManager.default
        for old in try manager.contentsOfDirectory(atPath: machines.path) where old.hasPrefix(Self.staging) {
            try manager.removeItem(at: machines.appendingPathComponent(old))
        }
        let stage = machines.appendingPathComponent(Self.staging + config.name, isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try clone(source, stage.appendingPathComponent("disk.img"))
            try saveConfig(config, stage)
            guard renamex_np(stage.path, machines.appendingPathComponent(config.name).path, UInt32(RENAME_EXCL)) == 0 else {
                throw errno == EEXIST ? CLIError("machine \(config.name) already exists") : Self.failure("cannot save \(config.name)")
            }
        } catch {
            try? manager.removeItem(at: stage)
            throw error
        }
    }
}

extension MachineConfig {
    func clone(named new: String) -> MachineConfig {
        var copy = self
        copy.name = new
        copy.newIdentity = true
        copy.ready = false
        return copy
    }
}

enum MachineStartStep: Equatable {
    case alreadyRunning, boot, refuse
    /// `stopFirst`: an earlier first start was cut short, and its VM still runs with the identity of the source.
    case giveIdentity(stopFirst: Bool)
}

func machineStartStep(_ setup: MachineConfig.Setup, seeded: Bool, running: Bool) -> MachineStartStep {
    if setup == .needsIdentity { return .giveIdentity(stopFirst: running) }
    if running { return .alreadyRunning }
    return setup == .incomplete && !seeded ? .refuse : .boot
}

/// Held until this process ends, so a second start waits for a first start at work and takes over one that died.
/// The VM's own lock cannot tell the two apart.
func holdFirstStart(_ dir: URL) {
    let fd = open(dir.appendingPathComponent("first-start").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { die("cannot open the first start's lock: \(String(cString: strerror(errno)))") }
    guard waitFor({ flock(fd, LOCK_EX | LOCK_NB) == 0 }, seconds: 300) else {
        die("another command is still starting \(dir.lastPathComponent) for the first time. Try again when it has finished.")
    }
}

/// A clone's first start. The flag goes only when the new identity is on the disk and no minimal init is left running
/// in a systemd machine, so a start cut short anywhere is done again.
func giveIdentity(_ dir: URL, _ cfg: inout MachineConfig) {
    bootMachine(dir, cfg, systemd: false)
    var request = MachineRequest(); request.args = ["/bin/sh", "-c", ownIdentityScript]
    guard runMachineSession(socket: sock(dir), request: request, forwardInput: false) == 0 else {
        _ = powerOff(dir, seconds: 15)
        die("could not give \(cfg.name) a machine-id and SSH host keys of its own, so it was stopped. Start it to try again.")
    }
    if cfg.systemd == true { _ = powerOff(dir, seconds: 15) }
    cfg.newIdentity = nil
    cfg.ready = true
    writeConfig(cfg, dir)
    if cfg.systemd == true { bootMachine(dir, cfg, systemd: true) }
}

/// Runs as root in a clone's first boot, under the minimal init, so no service has read the old identity yet.
/// It can run again after a failure. The hostname needs nothing: the guest sets it from the machine's name at every boot.
let ownIdentityScript = """
set -e
id=$(tr -d - < /proc/sys/kernel/random/uuid)
test ${#id} = 32
rm -f /etc/machine-id
echo "$id" > /etc/machine-id
chmod 444 /etc/machine-id
if [ -f /var/lib/dbus/machine-id ] && [ ! -L /var/lib/dbus/machine-id ]; then echo "$id" > /var/lib/dbus/machine-id; fi
rm -f /var/lib/systemd/random-seed /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
if [ -x /usr/sbin/sshd ]; then ssh-keygen -A >/dev/null; fi
sync
"""
