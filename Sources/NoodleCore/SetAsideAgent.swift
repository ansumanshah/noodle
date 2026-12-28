import Darwin
import Foundation

/// The LaunchAgent of an app that was deleted. The engine moves it out of launchd's sight instead of removing it, because a
/// deleted app often comes back: put back from the Trash, or replaced by hand with a newer one. The next `noodle` command then
/// puts the agent back, with everything setup wrote in it.
public enum SetAsideAgent {
    /// Beside the agent. launchd reads only names that end in `.plist`.
    public static func file(for agent: URL) -> URL { agent.appendingPathExtension("app-deleted") }

    @discardableResult
    public static func setAside(_ agent: URL) -> Bool { rename(agent.path, file(for: agent).path) == 0 }

    /// Puts the agent back once its engine exists again. An agent written since then stays, and the old one goes.
    public static func restore(_ agent: URL) {
        let aside = file(for: agent)
        guard access(aside.path, F_OK) == 0 else { return }
        if access(agent.path, F_OK) == 0 { unlink(aside.path); return }
        guard let program = (NSDictionary(contentsOf: aside)?["ProgramArguments"] as? [String])?.first,
              FileManager.default.isExecutableFile(atPath: program) else { return }
        _ = renamex_np(aside.path, agent.path, UInt32(RENAME_EXCL))
    }
}
