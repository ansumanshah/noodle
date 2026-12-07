import Foundation
import NoodleModels
import Testing
@testable import NoodleCLI

@Suite struct MCPFolderSafetyTests {
    private let root: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("project"), withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }()
    private var project: String { root.appendingPathComponent("project").path }
    private var folders: MCPFolders { MCPFolders(file: root.appendingPathComponent("mcp.json"), home: root.path) }

    @Test func theListStartsEmptyAndRefusesRootAndHome() throws {
        #expect(folders.usable.isEmpty && folders.summary.contains("noodle mcp folders add"))
        #expect(throws: MCPFolders.Refused.self) { try folders.add("/") }
        #expect(throws: MCPFolders.Refused.self) { try folders.add(root.path) }
        #expect(throws: MCPFolders.Refused.self) { try folders.add("relative") }
        #expect(try folders.add(project) == project && folders.usable == [project])
        _ = try folders.remove(project)
        #expect(folders.usable.isEmpty)
    }

    @Test func aFolderReplacedByASymlinkIsNoLongerReadable() throws {
        _ = try folders.add(project)
        try FileManager.default.removeItem(atPath: project)
        try FileManager.default.createSymbolicLink(atPath: project, withDestinationPath: "/etc")
        #expect(folders.usable.isEmpty && folders.stored == [project])
    }

    @Test func aFIFOIsRefusedWithoutWaiting() async throws {
        let fifo = project + "/pipe"
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(throws: ModelToolError.self) { try ModelToolFiles.contents(of: fifo, folders: [project]) }
        let server = MCPServer(version: "t", folders: { [project] })
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_file","arguments":{"path":"\#(fifo)"}}}"#
        let reply = String(decoding: try #require(await server.reply(to: Data(request.utf8))), as: UTF8.self)
        #expect(reply.contains(#""isError":true"#))
    }

    @Test func aPathOutsideTheRootsIsRefusedOnTheOpenedFile() throws {
        try Data("x".utf8).write(to: URL(fileURLWithPath: project + "/a.txt"))
        #expect(throws: ModelToolError.self) { try ModelToolFiles.contents(of: project + "/a.txt", folders: ["/var/empty"]) }
        #expect(try ModelToolFiles.contents(of: project + "/a.txt", folders: [project]) == Data("x".utf8))
    }

    @Test func searchSaysWhichCapStoppedIt() throws {
        try Data("hit\nhit\nhit\n".utf8).write(to: URL(fileURLWithPath: project + "/a.txt"))
        try Data("hit\n".utf8).write(to: URL(fileURLWithPath: project + "/b.txt"))
        #expect(try MCPServer.search("hit", in: project, folders: [project], maximumHits: 2)
            .hasSuffix("[First 2 matches; search for something narrower.]"))
        #expect(try MCPServer.search("hit", in: project, folders: [project], maximumFiles: 1)
            .hasSuffix("[Stopped after 1 files; search a subfolder.]"))
        #expect(try MCPServer.search("hit", in: project, folders: [project], maximumBytes: 1).contains("[Stopped after reading"))
        #expect(try !MCPServer.search("hit", in: project, folders: [project]).contains("["))
    }
}
