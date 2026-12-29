import Darwin
import Foundation

/// After `noodle setup`, launchd holds the Docker socket and starts the engine at the first connection. A connection is then
/// also what a status check must not make, so Noodle's own clients ask here first.
public enum SleepingEngine {
    /// The name of the socket in the LaunchAgent, which the engine asks launchd for.
    public static let socketName = "Docker"

    /// The engine holds this lock for as long as it runs. Reading it takes nothing, so it cannot get in the way of a start.
    public static func isRunning(runDirectory: URL) -> Bool {
        let fd = open(runDirectory.appendingPathComponent("noodled.lock").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var lock = flock()
        lock.l_type = Int16(F_RDLCK); lock.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &lock) == 0 && lock.l_type != Int16(F_UNLCK)
    }

    /// Whether a connection to `socket` would start an engine that is not running.
    public static func wouldStart(socket path: String, agent: URL) -> Bool {
        guard let plist = NSDictionary(contentsOf: agent), let held = heldSocket(in: plist),
              URL(fileURLWithPath: held).resolvingSymlinksInPath() == URL(fileURLWithPath: path).resolvingSymlinksInPath() else { return false }
        // Resolve the same folder as the agent, even when a client uses an alias for the socket.
        let variables = plist["EnvironmentVariables"] as? [String: String] ?? [:]
        if variables["NOODLE_HOME"]?.isEmpty != false, let log = plist["StandardErrorPath"] as? String {
            // Older agents recorded the data folder in their log paths.
            return !isRunning(runDirectory: URL(fileURLWithPath: log).deletingLastPathComponent().appendingPathComponent("run"))
        }
        return !isRunning(runDirectory: NoodlePaths.resolve(environment: variables).runDir)
    }

    /// The socket the LaunchAgent has launchd hold. Nil for an agent written by an older Noodle.
    public static func heldSocket(agent: URL) -> String? {
        guard let plist = NSDictionary(contentsOf: agent) else { return nil }
        return heldSocket(in: plist)
    }

    private static func heldSocket(in plist: NSDictionary) -> String? {
        guard let sockets = plist["Sockets"] as? [String: Any],
              let docker = sockets[socketName] as? [String: Any] else { return nil }
        return docker["SockPathName"] as? String
    }

    /// Where launchd holds the socket: beside the agent, never in the data folder. launchd cannot make a socket on another disk,
    /// and it would make a missing data folder as root. `run/docker.sock` is a link to it.
    public static func socketPath(agent: URL) -> String { agent.deletingPathExtension().appendingPathExtension("sock").path }

    /// The LaunchAgent entries that make launchd hold the socket.
    public static func agentEntries(agent: URL) -> [String: Any] {
        ["Sockets": [socketName: ["SockPathName": socketPath(agent: agent), "SockPathMode": 0o600]],
         // launchd's default of 10 s would hold up a docker command that follows `noodle stop`.
         "ThrottleInterval": 1]
    }

    /// Whether the engine at `path` asks launchd for the socket. An older one, after a rollback, would be started over and over.
    public static func takesSocket(engine path: String) -> Bool {
        guard let program = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return true }
        return program.range(of: Data("launch_activate_socket".utf8)) != nil
    }

    /// Makes `socket` a link to the one launchd holds. Only while the engine is not running.
    public static func link(_ socket: URL, to held: String) throws {
        let files = FileManager.default
        if (try? files.destinationOfSymbolicLink(atPath: socket.path)) == held { return }
        unlink(socket.path)
        try files.createSymbolicLink(atPath: socket.path, withDestinationPath: held)
    }
}
