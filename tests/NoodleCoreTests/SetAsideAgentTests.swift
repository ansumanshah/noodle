import Foundation
import NoodleCore
import Testing

@Suite struct SetAsideAgentTests {
    private func agent(program: URL) throws -> URL {
        let root = program.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let agent = root.appendingPathComponent("test.plist")
        try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": [program.path]], format: .xml, options: 0).write(to: agent)
        return agent
    }

    private func program() -> URL { testFolder.appendingPathComponent(UUID().uuidString).appendingPathComponent("noodled") }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func anAgentComesBackOnlyWithItsEngine() throws {
        let program = program(); defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
        let agent = try agent(program: program)
        let before = try Data(contentsOf: agent)
        #expect(SetAsideAgent.setAside(agent))
        #expect(!exists(agent))
        SetAsideAgent.restore(agent)
        #expect(!exists(agent))
        #expect(FileManager.default.createFile(atPath: program.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
        SetAsideAgent.restore(agent)
        #expect(try Data(contentsOf: agent) == before)
        #expect(!exists(SetAsideAgent.file(for: agent)))
    }

    @Test func anAgentWrittenSinceThenStays() throws {
        let program = program(); defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
        let agent = try agent(program: program)
        #expect(SetAsideAgent.setAside(agent))
        try Data("new".utf8).write(to: agent)
        SetAsideAgent.restore(agent)
        #expect(try Data(contentsOf: agent) == Data("new".utf8))
        #expect(!exists(SetAsideAgent.file(for: agent)))
    }
}
