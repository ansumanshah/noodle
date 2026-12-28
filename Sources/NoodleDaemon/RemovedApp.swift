import Darwin
import Foundation
import NoodleCore

/// An app deleted without `noodle uninstall` leaves its LaunchAgent behind. launchd would go on holding the Docker socket for a
/// program that no longer exists, and every `docker` command would wait without an answer. The engine keeps running after its app is
/// deleted, so it takes the agent out of the way when it stops. Moving the app elsewhere counts too: the agent names the old place.
/// Noodle's own update never gets here, because it stops the engine before it swaps the app.
struct RemovedApp {
    private let label: String

    /// Moves the agent aside and removes its socket. Nil when the app is still there. This comes first at a stop: at logout launchd
    /// gives the engine a few seconds, and without these two files the next login has nothing to load.
    /// `socket` is `run/docker.sock`, a link to the socket launchd holds beside the agent file. Without that link nothing waits.
    init?(socket: URL) {
        guard let label = getenv("XPC_SERVICE_NAME").map({ String(cString: $0) }), let program = CommandLine.arguments.first,
              let held = try? FileManager.default.destinationOfSymbolicLink(atPath: socket.path), Self.isRemoved(program: program) else { return nil }
        let agent = URL(fileURLWithPath: held).deletingPathExtension().appendingPathExtension("plist")
        guard let plist = NSDictionary(contentsOf: agent), plist["Label"] as? String == label,
              (plist["ProgramArguments"] as? [String])?.first == program else { return nil }
        guard SetAsideAgent.setAside(agent) else {
            Self.log("\(program) is gone, but its LaunchAgent \(agent.path) could not be moved aside: \(String(cString: strerror(errno)))")
            return nil
        }
        unlink(held)   // launchd leaves it. With it gone, `docker` commands fail at once
        Self.log("\(program) is gone, so its LaunchAgent was set aside. Any `noodle` command puts it back when the app is there again")
        self.label = label
    }

    /// Unloads the agent, as the last thing the engine does. In a session of its own: launchd ends the engine's process group when
    /// the engine exits, and waits for that to finish the unload.
    func unload() {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        posix_spawn_file_actions_addinherit_np(&files, STDERR_FILENO)
        let arguments = ["launchctl", "bootout", "gui/\(getuid())/\(label)"].map { (text: String) in strdup(text) }
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let failure = posix_spawn(&pid, "/bin/launchctl", &files, &attributes, arguments + [nil], environ)
        if failure != 0 { Self.log("could not unload \(label): \(String(cString: strerror(failure)))") }
    }

    private static func log(_ text: String) { FileHandle.standardError.write(Data("noodled: \(text)\n".utf8)) }

    /// The app is gone but the folder it was in is not. A disk that is not there, or an app that is only half written, is no deletion.
    private static func isRemoved(program: String) -> Bool {
        guard program.hasPrefix("/") else { return false }
        let parts = program.split(separator: "/")
        let end = parts.lastIndex { $0.hasSuffix(".app") } ?? parts.count - 1
        let app = "/" + parts[...end].joined(separator: "/")
        let folder = (app as NSString).deletingLastPathComponent
        guard access(app, F_OK) != 0, errno == ENOENT, access(folder, F_OK) == 0 else { return false }
        // An unplugged disk can leave an ordinary folder in /Volumes under its name.
        guard parts.first == "Volumes", parts.count > 1 else { return true }
        var disk = stat(), volumes = stat()
        return stat("/Volumes/\(parts[1])", &disk) == 0 && stat("/Volumes", &volumes) == 0 && disk.st_dev != volumes.st_dev
    }
}
