import Foundation
import NoodleCore
import NoodleRunners

// noodle runners macos-vm: run macOS jobs in a throwaway VM instead of on this Mac (ADR 0036).

/// The VM host, next to noodle in a build folder or in the app bundle. Nil when neither has it.
func machineHost() -> String? {
    let here = selfDirectory()
    return [here + "/noodle-runner-vm", URL(fileURLWithPath: here).deletingLastPathComponent().appendingPathComponent("MacOS/noodle-runner-vm").path]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

func runnersMacVM(_ args: [String]) {
    do {
        switch args.first {
        case nil:
            guard let vm = try runnerStore.vmSettings() else { out("Off: macOS jobs run on this Mac (the default)"); return }
            out("macOS jobs run in throwaway clones of \(vm.base)" + (vm.xcode.map { ", offering xcode-\($0)" } ?? ""))
            do { try RunnerVM.check(base: vm.baseURL) } catch { out(error.localizedDescription) }
        case "--reset" where args.count == 1:
            sweepOldClones()
            try runnerStore.setVMSettings(nil)
            out("macOS jobs run on this Mac again")
        case "prepare" where args.count == 2:
            try prepareBase(baseFolder(args[1]))
        default:
            guard args.count == 1 || (args.count == 3 && args[1] == "--xcode" && !args[2].isEmpty && args[2].allSatisfy(\.isNumber)),
                  !args[0].hasPrefix("-") else { die(runnersUsage, code: 2) }
            let base = baseFolder(args[0])
            _ = try RunnerVM.machine(base)
            sweepOldClones()
            try runnerStore.setVMSettings(RunnerVMSettings(base: base.path, xcode: args.count == 3 ? args[2] : nil))
            out("macOS jobs now run in throwaway clones of \(base.path)")
            out("Prepare it once with `noodle runners macos-vm prepare` if you have not.")
        }
    } catch { die(error.localizedDescription) }
}

/// The helper only sweeps the current base, so leftovers of the old one go before the setting does. Held clones stay.
private func sweepOldClones() {
    if let old = try? runnerStore.vmSettings() { RunnerVM.sweep(base: old.baseURL) }
}

private func baseFolder(_ path: String) -> URL {
    do { return URL(fileURLWithPath: try VMSettings.canonicalDirectory(URL(fileURLWithPath: path).path), isDirectory: true) }
    catch { die("choose an existing machine folder: \(path)", code: 2) }
}

/// Puts the runner and the guest agent in a folder, and boots the base with that folder shared so you can install them.
private func prepareBase(_ base: URL) throws {
    try RunnerVM.check(base: base)
    guard let host = machineHost() else { die("noodle-runner-vm not found next to noodle") }
    let fm = FileManager.default
    out("Fetching the runner")
    let install = try macRunnerInstall()
    let share = runnerStore.directory.appendingPathComponent("macos-vm-install", isDirectory: true)
    try? fm.removeItem(at: share)
    try fm.createDirectory(at: share, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: share) }
    try fm.copyItem(at: install, to: share.appendingPathComponent("actions-runner"))
    try fm.copyItem(atPath: host, toPath: share.appendingPathComponent("noodle-runner-vm").path)
    try Data(guestInstallScript.utf8).write(to: share.appendingPathComponent("install.sh"))
    out("""
        In the window: install Xcode if jobs need it, then open Terminal and run
          sh "/Volumes/My Shared Files/install.sh"
        Turn on automatic login (System Settings > Users & Groups), then shut macOS down.
        """)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: host)
    process.arguments = ["prepare", "--base", base.path, "--share", share.path]
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 { die("the base machine stopped with an error") }
}

private let guestInstallScript = """
#!/bin/sh
set -eu
src=$(cd "$(dirname "$0")" && pwd)
tools="$HOME/Library/Application Support/Noodle"
rm -rf "$HOME/actions-runner"
cp -R "$src/actions-runner" "$HOME/actions-runner"
mkdir -p "$tools" "$HOME/Library/LaunchAgents"
cp "$src/noodle-runner-vm" "$tools/noodle-runner-vm"
cat >"$HOME/Library/LaunchAgents/dev.getnoodle.runner-agent.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>dev.getnoodle.runner-agent</string>
<key>ProgramArguments</key><array><string>$tools/noodle-runner-vm</string><string>agent</string></array>
<key>RunAtLoad</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin</string><key>LANG</key><string>en_US.UTF-8</string></dict>
</dict></plist>
PLIST
echo "Installed. Turn on automatic login, then shut down."
"""
