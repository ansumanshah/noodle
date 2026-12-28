import Foundation

/// What `docker volume create --opt type=... --opt o=... --opt device=...` (Compose: `driver_opts`) asks the `local` driver to mount.
/// Anything Noodle cannot mount is refused: an ignored option would leave an ordinary empty volume in its place.
enum LocalVolumeMount: Equatable {
    /// `o=bind`: a folder on the Mac.
    case folder(path: String, readOnly: Bool)
    /// `type=tmpfs`: memory shared by the containers that use the volume, empty again once the last one stops.
    case memory(options: String)

    /// Nil when there are no options: an ordinary volume.
    static func parse(_ options: [String: String]) throws -> LocalVolumeMount? {
        let options = options.filter { !$0.value.isEmpty }
        if let unknown = options.keys.sorted().first(where: { !["type", "o", "device", "size"].contains($0) }) {
            throw EngineError.invalid("invalid option: \"\(unknown)\"")
        }
        if options["size"] != nil {
            throw EngineError.invalid("the size option is not supported: volumes have no quota. For a limited volume in memory use type=tmpfs, device=tmpfs and o=size=100m")
        }
        if options.isEmpty { return nil }
        guard let type = options["type"] else { throw EngineError.invalid("missing required option: \"type\"") }
        guard let device = options["device"] else { throw EngineError.invalid("missing required option: \"device\"") }
        let o = (options["o"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if o.contains(where: { ["bind", "rbind"].contains($0) }) { return try folder(device, o) }
        switch type {
        case "tmpfs": return .memory(options: try TmpfsOptions.normalize(o))
        case "nfs", "nfs4", "cifs", "smb3":
            throw EngineError.invalid("volume type \(type) is not supported: Noodle's Linux has no network file system client. Use a folder on your Mac instead: type=none, o=bind, device=/absolute/folder")
        default:
            throw EngineError.invalid("volume type \(type) is not supported. Use type=none with o=bind for a folder on your Mac, or type=tmpfs for memory")
        }
    }

    private static func folder(_ device: String, _ o: [String]) throws -> LocalVolumeMount {
        guard device.hasPrefix("/") else {
            throw EngineError.invalid("device \"\(device)\" must be an absolute path. In a Compose file, write ${PWD}/folder for a folder next to it")
        }
        // Flags a folder shared from the Mac already behaves like, or that only tune access times.
        let harmless: Set<String> = ["bind", "rbind", "rw", "nodev", "defaults", "noatime", "nodiratime", "relatime", "strictatime",
                                     "private", "rprivate", "slave", "rslave"]
        if let unknown = o.first(where: { $0 != "ro" && !harmless.contains($0) }) {
            throw EngineError.invalid("option \"\(unknown)\" is not supported for a folder on your Mac")
        }
        return .folder(path: device, readOnly: o.contains("ro"))
    }
}

/// Mount options for memory: `docker run --tmpfs /x:...` and `type=tmpfs` volumes. The guest splits flags from data.
enum TmpfsOptions {
    static let flags: Set<String> = ["ro", "rw", "exec", "noexec", "suid", "nosuid", "dev", "nodev", "sync", "async", "dirsync", "atime", "noatime",
                                     "diratime", "nodiratime", "relatime", "norelatime", "strictatime", "nostrictatime"]
    private static let propagation: Set<String> = ["private", "rprivate", "slave", "rslave", "shared", "rshared", "unbindable", "runbindable", "defaults"]
    private static let data: Set<String> = ["size", "mode", "uid", "gid", "nr_inodes", "nr_blocks"]

    static func normalize(_ options: [String]) throws -> String {
        try options.filter { !propagation.contains($0) }.map { option in
            if flags.contains(option) { return option }
            let parts = option.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, data.contains(parts[0]), !parts[1].isEmpty else { throw EngineError.invalid("invalid tmpfs option \"\(option)\"") }
            switch parts[0] {
            case "size" where parts[1].hasSuffix("%"):
                guard let percent = Int(parts[1].dropLast()), (1...100).contains(percent) else { throw EngineError.invalid("invalid tmpfs size: '\(parts[1])'") }
                return option
            case "size": return "size=\(try Engine.parseSize(parts[1]))"
            case "mode":
                guard let mode = Int(parts[1], radix: 8), (0...0o7777).contains(mode) else { throw EngineError.invalid("invalid tmpfs mode: '\(parts[1])'") }
                return option
            default:
                guard parts[1].allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }) else { throw EngineError.invalid("invalid tmpfs option \"\(option)\"") }
                return option
            }
        }.joined(separator: ",")
    }
}
