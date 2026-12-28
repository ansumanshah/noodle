import Foundation

infix operator ?! : NilCoalescingPrecedence
func ?! <T>(value: T?, fail: @autoclosure () -> Never) -> T {
    if let value { return value }
    fail()
}

let machinesRoot = paths.root.appendingPathComponent("machines", isDirectory: true)

/// Official images, pinned by index digest. `docker pull` verifies the content against it.
let distroImages = [
    "ubuntu": "ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852",
    "alpine": "alpine:3.22@sha256:2e0b81d60597f449baa56dc25d355367869d2dca4cd57e866f1e2b52af3eb55f",
]

struct MachineConfig: Codable {
    var name: String
    var distro: String
    var image: String
    var cpus: Int
    var memoryMiB: Int
    var diskGiB: Int
    var user: String
    var uid: UInt32
    var share: String?
    var systemd: Bool? // absent in machines created before systemd support
    var ready: Bool   // false until the rootfs is extracted and sudo is installed
    var newIdentity: Bool? // true in a clone until its first start gives it a machine-id and SSH host keys of its own

    enum Setup: Equatable { case complete, needsIdentity, incomplete }

    /// A clone is saved with `ready` false, because an older noodle ignores `newIdentity` and would start it as it is.
    var setup: Setup { newIdentity == true ? .needsIdentity : ready ? .complete : .incomplete }
}

func machineDir(_ name: String) -> URL { machinesRoot.appendingPathComponent(name, isDirectory: true) }
func sock(_ dir: URL) -> String { dir.appendingPathComponent("s").path }

func validName(_ n: String) -> Bool {
    n.range(of: "^[a-z0-9][a-z0-9-]{0,30}$", options: .regularExpression) != nil
}

func loadMachine(_ name: String) -> (dir: URL, cfg: MachineConfig) {
    let dir = machineDir(name)
    guard validName(name), let data = try? Data(contentsOf: dir.appendingPathComponent("machine.json")),
          let cfg = try? JSONDecoder().decode(MachineConfig.self, from: data) else { die("no machine named \(name). See `noodle machine list`.") }
    return (dir, cfg)
}

func allMachines() -> [MachineConfig] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: machinesRoot.path)) ?? []
    return names.filter(validName).sorted().compactMap { n in
        (try? Data(contentsOf: machineDir(n).appendingPathComponent("machine.json"))).flatMap { try? JSONDecoder().decode(MachineConfig.self, from: $0) }
    }
}

func parseMemory(_ s: String) -> Int? {
    let t = s.lowercased()
    for (suffix, mult) in [("gib", 1024), ("g", 1024), ("mib", 1), ("m", 1)] where t.hasSuffix(suffix) {
        return Int(t.dropLast(suffix.count)).map { $0 * mult }
    }
    return Int(t)
}

func fmtBytes(_ b: UInt64) -> String {
    b >= 1 << 30 ? String(format: "%.1f GiB", Double(b) / Double(1 << 30)) : String(format: "%.0f MiB", Double(b) / Double(1 << 20))
}

func allocated(_ url: URL) -> UInt64 {
    var st = stat()
    return stat(url.path, &st) == 0 ? UInt64(st.st_blocks) * 512 : 0
}

func saveConfig(_ cfg: MachineConfig, _ dir: URL) throws {
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(cfg).write(to: dir.appendingPathComponent("machine.json"), options: .atomic)
}

func writeConfig(_ cfg: MachineConfig, _ dir: URL) {
    do { try saveConfig(cfg, dir) } catch { die("cannot write machine.json: \(error)") }
}
