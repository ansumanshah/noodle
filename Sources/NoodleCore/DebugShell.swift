import Foundation

/// A shell beside a running container that has none: a second container in its processes and network, removed on exit.
public enum DebugShell {
    /// The `noodle` command: `noodle debug CONTAINER`. The developer checks are its subcommands.
    public static let command = "debug"
    /// Alpine 3.22, the image Agent in Models uses too, so both need one download. Without a tag: with one, any local image of
    /// that name would be used, whatever is in it.
    public static let image = "docker.io/library/alpine@sha256:2e0b81d60597f449baa56dc25d355367869d2dca4cd57e866f1e2b52af3eb55f"
    /// On the helper, with the ID of the container it was opened for.
    public static let label = "dev.getnoodle.debug-shell"

    public static let missing = #"exec: "sh": executable file not found in $PATH"#

    /// What `docker exec CONTAINER sh` says, and only that: another missing program or a failed command is not it.
    public static func isMissing(output: String, exitCode: Int?) -> Bool {
        exitCode == 127 && output.contains(missing)
    }

    /// The part of `docker inspect` that decides how the helper joins.
    public struct Target: Decodable, Sendable, Equatable {
        struct RunState: Decodable, Equatable { let Running: Bool; let Paused: Bool? }
        struct Options: Decodable, Equatable { let Privileged: Bool?; let ReadonlyRootfs: Bool?; let PidMode: String?; let SecurityOpt: [String]? }
        struct Details: Decodable, Equatable { let Labels: [String: String]? }
        let Id: String, Name: String, State: RunState, HostConfig: Options, Config: Details

        public var id: String { Id }
        public var name: String { Name.hasPrefix("/") ? String(Name.dropFirst()) : Name }

        /// The helper's own name. It is in `docker ps` and in the app like any container, so it says what it is.
        public func helperName() -> String { "debug-shell-\(name)-\(UUID().uuidString.prefix(8).lowercased())" }

        public var isUp: Bool { State.Running && State.Paused != true }

        /// Why no debug shell can open here, or nil.
        public var refusal: String? {
            if !State.Running { return "\(name) is not running. A debug shell joins its processes, so start it first" }
            if State.Paused == true { return "\(name) is paused. Unpause it first" }
            // Process 1 is then the other container's, and so would be the files under /proc/1/root.
            if let mode = HostConfig.PidMode, mode.hasPrefix("container:") {
                return "\(name) shares the processes of another container. Open the debug shell for that one: \(mode.dropFirst(10).prefix(12))"
            }
            if Config.Labels?[GuestEgressRule.label] != nil { return GuestEgressRule.joinRefusal(name) }
            return nil
        }

        /// Reading the files of a container that runs as another user takes SYS_PTRACE. Privileged and unconfined containers
        /// run in their own VM, and only one of the same kind can join them.
        var rights: [String] {
            if HostConfig.Privileged == true { return ["--privileged"] }
            let unconfined = (HostConfig.SecurityOpt ?? []).contains { ["seccomp=unconfined", "seccomp:unconfined"].contains($0) }
            return ["--cap-add", "SYS_PTRACE"] + (unconfined ? ["--security-opt", "seccomp=unconfined"] : [])
        }

        public var opening: String {
            let files = HostConfig.ReadonlyRootfs == true
                ? "\(name) is read-only, so they cannot be changed, except in its volumes and temporary folders."
                : "A change there is a real change to \(name)."
            return "Debug shell for \(name). Its files are under /proc/1/root. \(files) Type exit to leave."
        }

        /// The docker arguments after the host.
        public func arguments(helper: String, terminal: Bool = true) -> [String] {
            ["run", "--rm", terminal ? "-it" : "-i", "--name", helper, "--label", "\(DebugShell.label)=\(Id)",
             "--pid", "container:" + Id, "--network", "container:" + Id] + rights
                + [DebugShell.image, "sh", "-c", #"printf '%s\n' "$1" >&2; exec sh"#, "sh", opening]
        }
    }
}
