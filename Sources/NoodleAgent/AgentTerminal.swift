import Darwin
import Foundation

/// The docker command a run waits for: read line by line, or open in the person's terminal.
protocol AgentProcess: AnyObject {
    var isRunning: Bool { get }
    func terminate()
    @discardableResult func wait() -> Int32
}

extension StreamingProcess: AgentProcess {}

extension AgentRunConfig {
    /// Why an interactive session cannot start here, or nil.
    public static func interactiveRefusal(json: Bool, stdinIsTerminal: Bool, stdoutIsTerminal: Bool, inForeground: Bool = true) -> String? {
        if json { return "--interactive cannot be used with --json" }
        guard stdinIsTerminal, stdoutIsTerminal else {
            return "--interactive needs a terminal for input and output. Run it without a pipe, or leave --interactive out and use --task"
        }
        return inForeground ? nil : "--interactive cannot run in the background"
    }

    /// Where Claude Code signs in to a Pro or Max plan. Allowing one would let a login finish inside an interactive session.
    public static func isSignInSite(_ host: String) -> Bool {
        ["claude.ai", "claude.com"].contains { host.lowercased() == $0 || host.lowercased().hasSuffix("." + $0) }
    }
}

extension AgentOrchestrator {
    /// Docker's client can end before the container does: its detach keys were typed, or the terminal closed. It may
    /// report success then, but Claude Code did not finish.
    func closeSession(_ process: any AgentProcess, plan: AgentSandboxPlan) {
        if docker.run(plan.agentIsRunning).out == "true" {
            (process as? TerminalProcess)?.leftRunning = true
            lock.withLock { stopReason = stopReason ?? .cancelled }
        }
        docker.run(plan.killAgent)
    }
}

extension DockerCLI {
    /// Runs docker on the caller's own terminal.
    func attach(_ args: [String]) throws -> TerminalProcess {
        try TerminalProcess(executable: executable, args: args, environment: environment)
    }
}

/// A command that owns the terminal until it ends. Foundation's Process starts a new process group, and a command
/// outside the foreground group is stopped as soon as it reads the terminal, so this one stays in the caller's group.
public final class TerminalProcess: AgentProcess, @unchecked Sendable {
    private let pid: pid_t
    private let modes: termios?
    private let lock = NSLock()
    private var code: Int32?
    private var restored = false
    /// Set before `wait` when the command inside was cut off, whatever docker's exit code says.
    var leftRunning = false
    /// Off for a plain shell, which never leaves the screen in another mode when it ends with an error.
    public var resetsScreen = true

    public init(executable: String, args: [String], environment: [String: String]) throws {
        var current = termios()
        modes = tcgetattr(STDIN_FILENO, &current) == 0 ? current : nil

        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw AgentError.docker("cannot start docker") }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw AgentError.docker("cannot start docker") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        // The run ignores these signals to be able to clean up; docker must not inherit that.
        var defaults = sigset_t(), mask = sigset_t()
        sigemptyset(&defaults)
        sigemptyset(&mask)
        for number in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGTTOU] { sigaddset(&defaults, number) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        // Only the terminal is passed on: not the run lock, and not the pipe that carried the key.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] { posix_spawn_file_actions_addinherit_np(&actions, fd) }

        var arguments = ([executable] + args).map { strdup($0) } + [nil]
        var variables = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer {
            for argument in arguments { free(argument) }
            for variable in variables { free(variable) }
        }
        var child: pid_t = 0
        let status = posix_spawn(&child, executable, &actions, &attributes, &arguments, &variables)
        guard status == 0 else { throw AgentError.docker("cannot start docker: \(String(cString: strerror(status)))") }
        pid = child
    }

    public var isRunning: Bool {
        lock.withLock {
            guard code == nil else { return false }
            var status: Int32 = 0
            let ended = waitpid(pid, &status, WNOHANG)
            if ended == pid {
                let signal = status & 0x7f
                code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
            } else if ended < 0, errno != EINTR {
                code = 127
            }
            return code == nil
        }
    }

    /// Called once the container is gone. Docker then ends by itself; the signals are for when it does not.
    public func terminate() {
        for signal in [0, SIGTERM, SIGKILL] {
            guard isRunning else { return }
            kill(pid, signal)
            let deadline = Date().addingTimeInterval(2)
            while isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        }
    }

    /// Waits for the end, then gives the terminal back as it was.
    @discardableResult
    public func wait() -> Int32 {
        while isRunning { Thread.sleep(forTimeInterval: 0.05) }
        let (code, first) = lock.withLock { () -> (Int32, Bool) in defer { restored = true }; return (self.code ?? 127, !restored) }
        if first { restore(clean: !resetsScreen || (code == 0 && !leftRunning)) }
        return code
    }

    /// Leaves the alternate screen, turns off mouse, focus, paste and keyboard reports, shows the cursor, goes to the last line.
    static let resetSequence = "\u{1B}[?1049l\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?2026l\u{1B}[?2031l"
        + "\u{1B}[<u\u{1B}[>4m\u{1B}[0m\u{1B}[?7h\u{1B}[?25h\u{1B}[999;1H\r\n"

    private func restore(clean: Bool) {
        guard var modes else { return }
        // Setting modes from outside the foreground group would stop this process before it has cleaned up.
        let old = signal(SIGTTOU, SIG_IGN)
        defer { _ = signal(SIGTTOU, old) }
        tcsetattr(STDIN_FILENO, TCSANOW, &modes)
        guard !clean, isatty(STDOUT_FILENO) == 1 else { return }
        // Killed, so Claude Code could not do this itself. Late mouse reports must not end up in the shell.
        let bytes = Array(Self.resetSequence.utf8)
        _ = write(STDOUT_FILENO, bytes, bytes.count)
        tcflush(STDIN_FILENO, TCIFLUSH)
    }
}
