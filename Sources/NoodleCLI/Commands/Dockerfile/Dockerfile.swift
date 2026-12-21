import Foundation
import NoodleCore

/// `noodle dockerfile check <file|folder> [--json]`: the same suggestions the app shows beside a Dockerfile.
func cmdDockerfile(_ args: [String]) {
    let rest = Array(args.dropFirst())
    let paths = rest.filter { $0 != "--json" }
    guard args.first == "check", paths.count == 1, !paths[0].hasPrefix("-") else { usageDie(CommandTable.groupHelp("dockerfile")) }
    let loaded: DockerfileFolder
    do { loaded = try DockerfileFolder.read(URL(fileURLWithPath: paths[0])) } catch { die(error.localizedDescription) }
    let findings = loaded.findings
    if rest.contains("--json") {
        jsonOut(["schemaVersion": 1, "file": loaded.file.path, "findings": findings.map { finding -> [String: Any] in
            var row: [String: Any] = ["rule": finding.rule.rawValue, "title": finding.rule.title, "reason": finding.reason,
                                      "fixable": finding.fix != nil]
            if let line = finding.line { row["line"] = line }
            return row
        }])
        return
    }
    guard !findings.isEmpty else { out("No suggestions for \(paths[0])."); return }
    for finding in findings {
        let place = finding.line.map { "\(paths[0]):\($0)" } ?? loaded.dockerignoreURL.path
        out("\(place): \(finding.rule.title). \(finding.reason)")
    }
}

/// `noodle open <Dockerfile|folder>`: shows the file in the Noodle app, whatever its name.
func cmdOpen(_ args: [String]) {
    guard args.count == 1, !args[0].hasPrefix("-") else { usageDie("usage: noodle open <Dockerfile|folder>") }
    guard let file = DockerfileFolder.resolve(URL(fileURLWithPath: args[0])) else { die("no Dockerfile at \(args[0])") }
    // By bundle ID, so files with no extension still reach Noodle.
    let result = run("/usr/bin/open", ["-b", "dev.getnoodle.Noodle", file.path])
    guard result.code == 0 else { die(result.out.isEmpty ? "could not open the Noodle app" : result.out) }
}
