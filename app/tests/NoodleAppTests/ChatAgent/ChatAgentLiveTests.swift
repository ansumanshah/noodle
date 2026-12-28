import Foundation
import Testing
@testable import NoodleApp

/// A real project's tests in the real containers, on a test engine:
/// `NOODLE_TOOLS_SOCKET=/path/docker.sock swift test --filter ChatAgentLive`. Downloads the images, so it never runs on its own.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NOODLE_TOOLS_SOCKET"] != nil))
struct ChatAgentLiveTests {
    private func session(_ files: [String: String]) async throws -> (ChatAgentSession, URL) {
        // Under home: the engine shares it, and not the temporary folder.
        let parent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".noodle-agent-live-\(UUID().uuidString)")
        let source = parent.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for (name, text) in files { try text.write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let container = DockerChatAgentContainer(socket: ProcessInfo.processInfo.environment["NOODLE_TOOLS_SOCKET"] ?? "")
        let session = ChatAgentSession(container: container, root: parent.appendingPathComponent("root"), protected: [])
        session.trash = ChatAgentFixture.trash(in: parent)
        session.level = .free
        await session.start(folder: source, conversation: UUID())
        #expect(session.phase == .ready, "\(session.phase)")
        return (session, parent)
    }

    private func run(_ session: ChatAgentSession, _ command: String) async throws -> String {
        try await session.run(ChatAgentFixture.request("run_command", ["command": command])).text
    }

    nonisolated static let projects: [(ChatAgentToolchain, String, [String: String])] = [
        (.node, "node --test", ["sum.test.js": "const t=require('node:test');const a=require('node:assert');t('adds',()=>a.equal(1+1,2))\n"]),
        (.python, "python3 -m unittest -v", ["test_sum.py": "import unittest\nclass T(unittest.TestCase):\n    def test_adds(self): self.assertEqual(1+1, 2)\n"]),
        (.go, "go test ./...", ["go.mod": "module example.test/sum\n\ngo 1.27\n",
                                "sum_test.go": "package sum\n\nimport \"testing\"\n\nfunc TestAdds(t *testing.T) { if 1+1 != 2 { t.Fail() } }\n"]),
    ]

    @Test(arguments: projects.indices) func aProjectsTestsRunWithItsToolchainAndNoNetwork(_ index: Int) async throws {
        let (toolchain, command, files) = Self.projects[index]
        let (session, parent) = try await session(files)
        defer { try? FileManager.default.removeItem(at: parent) }
        #expect(try await run(session, command).hasPrefix("exit 127"))
        await session.change { $0.toolchain = toolchain; $0.memoryGiB = 2 }
        #expect(session.phase == .ready && session.setup.toolchain == toolchain, "\(session.notice ?? "")")
        let output = try await run(session, command)
        #expect(output.hasPrefix("exit 0"), "\(output)")
        #expect(try await run(session, "touch /usr/x").hasPrefix("exit 1"))
        #expect(try await !run(session, "ls /sys/class/net").contains("eth"))
        // Stop ends what runs, and the container still answers.
        async let long = run(session, "sleep 60")
        try await Task.sleep(for: .seconds(1))
        try await session.killProcesses()
        #expect(try await long.hasPrefix("exit 137"))
        _ = try await session.run(ChatAgentFixture.request("write_file", ["path": "new.txt", "content": "hi\n"]))
        #expect(try await run(session, "cat new.txt").contains("hi"))
        await session.end()
    }

    @Test(arguments: [(ChatAgentToolchain.node, "npm install --no-fund --no-audit is-odd && node -e \"require('is-odd')\""),
                      (.python, "pip install -q six && python3 -c 'import six'")])
    func packagesInstallWithInternetOn(_ toolchain: ChatAgentToolchain, _ command: String) async throws {
        let (session, parent) = try await session(["a.txt": "a\n"])
        defer { try? FileManager.default.removeItem(at: parent) }
        await session.change { $0.toolchain = toolchain; $0.internet = true }
        let output = try await run(session, command)
        #expect(output.hasPrefix("exit 0"), "\(output)")
        await session.end()
    }
}
