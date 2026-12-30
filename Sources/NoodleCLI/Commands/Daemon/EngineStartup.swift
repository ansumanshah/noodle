import Foundation
import NoodleCore

/// A one-shot client at login. The socket-activated engine exits when there is no waiting client.
enum EngineLogin {
    static let label = agentLabel + ".login"
    static let file = plistURL.deletingLastPathComponent().appendingPathComponent(label + ".plist")

    static var owned: Bool {
        guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
              let plist = NSDictionary(contentsOf: file), plist["Label"] as? String == label,
              let args = plist["ProgramArguments"] as? [String], args.count == 2, args[1] == "start",
              URL(fileURLWithPath: args[0]).lastPathComponent == "noodle",
              let variables = plist["EnvironmentVariables"] as? [String: String],
              variables["NOODLE_LOGIN_ITEM"] == "1" else { return false }
        return variables["NOODLE_AGENT_LABEL"] == agentLabel && variables["HOME"] == home
    }

    static var enabled: Bool {
        owned && NSDictionary(contentsOf: file)?["RunAtLoad"] as? Bool == true
    }

    static func install() throws {
        guard let agent = NSDictionary(contentsOf: plistURL), agent["Label"] as? String == agentLabel,
              let program = (agent["ProgramArguments"] as? [String])?.first,
              setupFM.isExecutableFile(atPath: program) else { throw CLIError("run 'noodle setup' first") }
        let receipt = setupReceipt()
        let candidates = [(setupBin.appendingPathComponent("noodle"), "cli-sha256"),
                          (paths.root.appendingPathComponent("bin/noodle"), "fallback-cli-sha256")]
        guard let (cli, _) = candidates.first(where: { path, key in
            guard let hash = receipt[key], setupFM.isExecutableFile(atPath: path.path) else { return false }
            return (try? Digest.sha256(file: path)) == hash
        }) else { throw CLIError("cannot verify the installed CLI. Run 'noodle setup --no-use' first.") }
        var variables = ["HOME": home, "NOODLE_AGENT_LABEL": agentLabel, "NOODLE_LOGIN_ITEM": "1"]
        if let environment = agent["EnvironmentVariables"] as? [String: String] {
            variables["NOODLE_HOME"] = environment["NOODLE_HOME"]
        }
        let plist: [String: Any] = [
            "Label": label, "RunAtLoad": true, "KeepAlive": false,
            "ProgramArguments": [cli.path, "start"], "EnvironmentVariables": variables,
            "AssociatedBundleIdentifiers": ["dev.getnoodle.Noodle"],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: file, options: owned ? .atomic : .withoutOverwriting)
    }

    static func remove() throws {
        if owned { try setupFM.removeItem(at: file) }
    }
}

func cmdEngineStartup(_ args: [String]) {
    guard args == ["--login"] || args == ["--no-login"] else {
        usageDie("usage: noodle startup --login | --no-login")
    }
    do {
        if setupFM.fileExists(atPath: EngineLogin.file.path), !EngineLogin.owned {
            throw CLIError("another login item occupies \(EngineLogin.file.path). Left it unchanged.")
        }
        if args == ["--login"] {
            try EngineLogin.install()
            out("Noodle will start the engine at your next login.")
        } else {
            try EngineLogin.remove()
            out("Noodle's login start is off. The current engine is unchanged.")
        }
    } catch { die(error.localizedDescription) }
}

struct EngineStartup {
    let installed = setupFM.fileExists(atPath: plistURL.path)
    let socketConfigured = SleepingEngine.heldSocket(agent: plistURL) != nil
    let startAtLogin = EngineLogin.enabled

    var description: String {
        guard installed else { return "not installed (run 'noodle setup')" }
        if startAtLogin { return socketConfigured ? "at login and on Docker socket access" : "at login" }
        return socketConfigured ? "Docker socket activation configured, login start off" : "manual (run 'noodle start'), login start off"
    }
}
