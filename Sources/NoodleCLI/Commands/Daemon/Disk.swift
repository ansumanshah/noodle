import Darwin
import Foundation
import NoodleCore

/// Bytes `data.img` occupies on the Mac (allocated blocks, not its sparse length).
func diskImageAllocatedBytes() -> UInt64? {
    var st = stat()
    return stat(paths.dataDisk.path, &st) == 0 ? UInt64(st.st_blocks) * 512 : nil
}

func diskReclaimJSON(freedBytes: UInt64, diskBytes: UInt64?) -> [String: Any] {
    ["schemaVersion": 1, "freedBytes": freedBytes, "diskBytes": diskBytes as Any? ?? NSNull()]
}

private let diskUsage = "usage: noodle disk reclaim [--json] | noodle disk autoprune [DAYS|off]"

/// `noodle disk autoprune`: show or set `image_prune_days`. The engine reads it at its next daily check.
private func autoprune(_ value: String?) {
    // A vm.json that does not decode would load as defaults and be overwritten by the save below.
    do { try VMSettings.validateFile(paths: paths) } catch { die("\(error)", code: ExitCode.failure) }
    var settings = VMSettings.load(paths: paths)
    if let value {
        guard value == "off" || (Int(value) ?? 0) > 0 else { usageDie(diskUsage) }
        settings.imagePruneDays = Int(value)
        do { try settings.save(paths: paths) } catch { die("cannot save settings: \(error.localizedDescription)", code: ExitCode.failure) }
    }
    if let days = settings.imagePruneDays, days > 0 {
        out("Images no container has used for \(days) days are removed. Volumes are never touched.")
    } else {
        out("Unused images are kept. Turn on with: noodle disk autoprune 7")
    }
}

func cmdDisk(_ args: [String]) {
    if args.first == "autoprune", args.count <= 2 { return autoprune(args.dropFirst().first) }
    guard args.first == "reclaim", args.dropFirst().allSatisfy({ $0 == "--json" }) else { usageDie(diskUsage) }
    let before = diskImageAllocatedBytes()
    // A first trim of a large disk discards every free extent; later ones only what was freed since.
    let http = DockerHTTP(socketPath: socketPath, timeout: 600)
    guard ping() else { engineDownDie() }
    guard let reply = try? http.request("POST", "/noodle/disk/reclaim"), reply.status == 200 else { die("could not trim the Linux disk", code: ExitCode.failure) }
    let after = diskImageAllocatedBytes()
    let freed = before.flatMap { b in after.map { b > $0 ? b - $0 : 0 } } ?? 0
    if args.contains("--json") { jsonOut(diskReclaimJSON(freedBytes: freed, diskBytes: after)); return }
    out(freed > 0 ? "Freed \(freed >> 20) MiB; the Linux disk now uses \((after ?? 0) >> 20) MiB on this Mac" : "Nothing to free")
}
