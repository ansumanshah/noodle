import Foundation
import NoodleAgent
import NoodleCore

/// `noodle debug CONTAINER`: the container's own shell, or a debug shell beside it when it has none.
func cmdDebugShell(_ name: String) -> Never {
    guard let docker = which("docker") else { die("docker CLI not found. Run `noodle tools install` or put docker on PATH.", code: 127) }
    guard let reply = httpGet("/containers/\(podEscape(name))/json", timeoutSeconds: 20) else { engineDownDie() }
    guard reply.status == 200, let target = try? JSONDecoder().decode(DebugShell.Target.self, from: reply.body) else {
        die(reply.status == 404 ? "no such container: \(name)" : "the Noodle engine could not describe \(name)")
    }
    let terminal = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
    if !target.isUp, let refusal = target.refusal { die(refusal) }
    let own = dk(["exec", target.id, "sh", "-c", "exit 0"], timeout: 20)
    if own.code == 0 { openOwnShell(of: target, docker: docker, terminal: terminal) }
    guard DebugShell.isMissing(output: own.out, exitCode: Int(own.code)) else {
        die(own.out.isEmpty ? "cannot open a shell in \(target.name)" : own.out)
    }
    if let refusal = target.refusal { die(refusal) }
    exit(openDebugShell(beside: target, docker: docker, terminal: terminal))
}

private func openOwnShell(of target: DebugShell.Target, docker: String, terminal: Bool) -> Never {
    let args = [docker, "exec", terminal ? "-it" : "-i", target.id, "sh", "-c",
                "if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi"]
    var argv = args.map { strdup($0) } + [nil]
    var variables = engineDockerEnvironment.map { strdup($0.key + "=" + $0.value) } + [nil]
    execve(docker, &argv, &variables)
    die("cannot run docker: \(String(cString: strerror(errno)))", code: 126)
}

/// Docker leaves the helper running when its terminal closes or the client is killed, so this waits and removes it. The app
/// runs this command in its own terminal, so a closed tab and a crashed app end here too.
private func openDebugShell(beside target: DebugShell.Target, docker: String, terminal: Bool) -> Int32 {
    let helper = target.helperName()
    if dk(["image", "inspect", DebugShell.image], timeout: 20).code != 0 {
        err("The debug shell needs a small Alpine image, about 4 MB. It is downloaded once.")
    }
    do {
        let process = try TerminalProcess(executable: docker, args: target.arguments(helper: helper, terminal: terminal),
                                          environment: engineDockerEnvironment)
        process.resetsScreen = false
        // Ctrl-C belongs to the shell, or to docker while it downloads the image: both get it from the terminal.
        let signals = StopSignals { number in if number != SIGINT { process.terminate() } }
        defer { signals.cancel() }
        let code = process.wait()
        // A client that was cut off may have asked for the helper just before, so look once more.
        if [128 + SIGHUP, 128 + SIGTERM, 128 + SIGKILL].contains(code) { remove(helper); sleep(1) }
        remove(helper)
        return code
    } catch { die(error) }
}

private func remove(_ helper: String) {
    let removed = dk(["rm", "-f", helper], timeout: 20)
    if removed.code != 0, !removed.out.contains("No such container") {
        err("noodle: \(helper) may still be there. Remove it with: docker rm -f \(helper)")
    }
}
