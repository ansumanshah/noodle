import Foundation
import NoodleCore
import Testing
@testable import NoodleApp

/// A container without a shell offers a debug shell, and only then.
@MainActor @Suite struct DebugShellAppTests {
    static let container = ContainerSummary(id: "abc123", names: ["/api"], image: "gateway:1", state: "running", status: "Up 2 minutes", created: 0)
    nonisolated static let missing = #"exec: "sh": executable file not found in $PATH"#

    @Test func runOffersADebugShellOnlyWhenTheShellIsMissing() async throws {
        let model = RunModel()
        for (output, code, offered) in [(Self.missing, 127, true), ("sh: curl: not found", 127, false), (Self.missing, 127, true), ("ok", 0, false)] {
            model.command = "curl localhost"
            await model.submit(id: "abc123", service: DemoDocker(mode: .empty))
            let run = try #require(model.runs.first)
            model.finish(run.id, container: "abc123", ContainerExecResult(output: output, exitCode: code))
            #expect((model.withoutShell == "abc123") == offered)
            #expect((model.runs.first?.failed != nil) == offered)
        }
    }

    @Test func aDebugShellRunsTheNoodleCommandForThisFolder() {
        let launch = TerminalLaunch.debugShell(noodle: URL(fileURLWithPath: "/tools/noodle"), home: URL(fileURLWithPath: "/data/n"),
                                               containerID: "abc123", inherited: ["NOODLE_HOME": "/other", "PATH": "/usr/bin"])
        #expect(launch.executable == "/tools/noodle" && launch.arguments == [DebugShell.command, "abc123"])
        #expect(launch.environment.contains("NOODLE_HOME=/data/n") && !launch.environment.contains("NOODLE_HOME=/other"))
        #expect(launch.guestCleanup == nil && launch.forNewPane() == launch)
    }

    /// Killing it would leave the helper container running, so closing its pane must let it finish.
    @Test func closingItsPaneLetsTheCommandCleanUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("debug-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = "trap 'sleep 1; touch \(folder.path)/cleaned; exit' HUP TERM; touch \(folder.path)/ready; while :; do sleep 0.05; done"
        let launch = TerminalLaunch(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH=/usr/bin:/bin"],
                                    managedDocker: nil, endsItself: true)
        let session = TerminalSession(launch: launch, demo: false)
        _ = session.makeTerminal(onFocus: {})
        try await appears(folder.appendingPathComponent("ready"))
        session.stop()
        try await appears(folder.appendingPathComponent("cleaned"))
    }

    private func appears(_ file: URL) async throws {
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent)")
    }

    @Test func aTerminalSaysTheContainerHasNoShell() throws {
        let launch = TerminalLaunch.make(socketPath: "/tmp/n.sock", docker: URL(fileURLWithPath: "/tmp/tools/docker"), containerID: "abc123", inherited: [:])
        for (text, code, offered) in [(Self.missing, Int32(127), true), (Self.missing, 0, false), ("sh: x: not found", 127, false)] {
            let session = TerminalSession(launch: launch, demo: true)
            let view = session.makeTerminal(onFocus: {})
            view.feed(text: "\r\n" + text + "\r\n")
            session.processTerminated(source: view, exitCode: code)
            #expect((session.containerWithoutShell == "abc123") == offered)
            session.stop()
        }
    }
}
