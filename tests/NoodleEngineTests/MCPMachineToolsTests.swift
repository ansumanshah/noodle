import Darwin
import Foundation
import Testing
@testable import NoodleCLI

/// The `machine_*` tools against a fake guest helper on a unix socket: the same line protocol `noodle-computer` speaks.
@Suite struct MCPMachineToolsTests {
    /// Short, because unix socket paths stop at 104 bytes.
    private let home = testFolder.appendingPathComponent("nm-\(UUID().uuidString.prefix(8))", isDirectory: true)

    /// Serves one connection per call: records the request line and answers with `answer`.
    private final class FakeHelper: @unchecked Sendable {
        let path: String
        private let fd: Int32
        private let lock = NSLock()
        private var seen: [[String: Any]] = []
        var requests: [[String: Any]] { lock.withLock { seen } }

        init(path: String, answer: @escaping @Sendable ([String: Any]) -> [String: Any]) throws {
            self.path = path
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in path.utf8.enumerated() { raw[i] = b } }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            try #require(bound == 0 && listen(fd, 4) == 0)
            let fd = fd
            Thread.detachNewThread { [self] in
                while true {
                    let client = accept(fd, nil, nil)
                    guard client >= 0 else { return }
                    var line = Data(), byte: UInt8 = 0
                    while read(client, &byte, 1) == 1, byte != 0x0A { line.append(byte) }
                    let request = (try? JSONSerialization.jsonObject(with: line) as? [String: Any]) ?? [:]
                    lock.withLock { seen.append(request) }
                    let reply = (try? JSONSerialization.data(withJSONObject: answer(request))) ?? Data()
                    _ = (reply + Data("\n".utf8)).withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                    close(client)
                }
            }
        }

        deinit { close(fd); unlink(path) }
    }

    private func server(input: Bool = true) -> MCPServer {
        MCPServer(version: "test", folders: { [] }, machines: MCPMachineTools(home: home, input: input))
    }

    private func call(_ name: String, _ arguments: [String: Any], input: Bool = true) async throws -> (content: [[String: Any]], isError: Bool) {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
        let reply = try #require(await server(input: input).reply(to: try JSONSerialization.data(withJSONObject: request)))
        let result = try #require((try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["result"] as? [String: Any])
        return (try #require(result["content"] as? [[String: Any]]), result["isError"] as? Bool ?? false)
    }

    @Test func treeAndActionsForwardTheirArgumentsAsOneLine() async throws {
        let helper = try FakeHelper(path: home.path + "/computer/mac.sock") { ["ok": true, "text": "op \($0["op"] ?? "?")"] }
        defer { try? FileManager.default.removeItem(at: home) }
        let tree = try await call("machine_tree", ["app": "Finder"])
        #expect(tree.content.first?["text"] as? String == "op tree" && !tree.isError)
        _ = try await call("machine_click", ["machine": "mac", "ref": 12, "count": 2])
        let sent = helper.requests
        #expect(sent.count == 2)
        #expect(sent[0]["op"] as? String == "tree" && sent[0]["app"] as? String == "Finder")
        #expect(sent[1]["op"] as? String == "click" && sent[1]["ref"] as? Int == 12 && sent[1]["count"] as? Int == 2 && sent[1]["machine"] == nil)
    }

    @Test func screenshotComesBackAsImageContent() async throws {
        let helper = try FakeHelper(path: home.path + "/computer/mac.sock") { _ in ["ok": true, "png": "iVBORw0K", "text": "Screenshot 1440x900."] }
        defer { try? FileManager.default.removeItem(at: home); _ = helper }
        let shot = try await call("machine_screenshot", [:])
        #expect(shot.content.first?["type"] as? String == "image" && shot.content.first?["mimeType"] as? String == "image/png")
        #expect(shot.content.first?["data"] as? String == "iVBORw0K" && shot.content.last?["text"] as? String == "Screenshot 1440x900.")
    }

    @Test func helperErrorsBecomeToolErrors() async throws {
        let helper = try FakeHelper(path: home.path + "/computer/mac.sock") { _ in ["ok": false, "error": "Accessibility is off."] }
        defer { try? FileManager.default.removeItem(at: home); _ = helper }
        let answer = try await call("machine_key", ["key": "cmd+n"])
        #expect(answer.isError && answer.content.first?["text"] as? String == "Accessibility is off.")
    }

    @Test func machinesAreFoundByNameAndOneIsTheDefault() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let tools = MCPMachineTools(home: home)
        #expect(throws: (any Error).self) { try tools.socket(for: nil) }
        let mac = try FakeHelper(path: home.path + "/computer/mac.sock") { _ in [:] }
        #expect(try tools.socket(for: nil) == mac.path)
        let linux = try FakeHelper(path: home.path + "/machines/dev/computer") { _ in [:] }
        #expect(try tools.socket(for: "dev") == linux.path)
        #expect(throws: (any Error).self) { try tools.socket(for: nil) }
        #expect(throws: (any Error).self) { try tools.socket(for: "../computer/mac") }
        #expect(throws: (any Error).self) { try tools.socket(for: "absent") }
    }

    @Test func aStoppedMachineIsAToolErrorNotAHang() async throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent("computer"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: home.path + "/computer/gone.sock", contents: nil)
        defer { try? FileManager.default.removeItem(at: home) }
        let answer = try await call("machine_tree", [:])
        #expect(answer.isError && (answer.content.first?["text"] as? String ?? "").contains("not running"))
    }

    @Test func inputIsOptIn() async throws {
        let helper = try FakeHelper(path: home.path + "/computer/mac.sock") { _ in ["ok": true, "text": "done"] }
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(MCPMachineTools(home: home).tools.compactMap { $0["name"] as? String } == MCPMachineTools.readNames)
        #expect(throws: (any Error).self) { try MCPMachineTools(home: home).call("machine_click", ["ref": 1]) }
        let unlisted = try #require(await server(input: false).reply(to: Data(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"machine_click","arguments":{"ref":1}}}"#.utf8)))
        #expect(String(decoding: unlisted, as: UTF8.self).contains("-32602"))
        #expect(try await call("machine_tree", [:], input: false).isError == false)
        #expect(helper.requests.count == 1)
    }

    @Test func onlyTreeAndScreenshotAreReadOnly() {
        let readOnly = MCPMachineTools.tools.filter { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true }
        #expect(readOnly.compactMap { $0["name"] as? String } == MCPMachineTools.readNames)
        let destructive = MCPMachineTools.tools.filter { ($0["annotations"] as? [String: Any])?["destructiveHint"] as? Bool == true }
        #expect(destructive.count == 4)
        #expect(MCPMachineTools.tools.compactMap { $0["name"] as? String } == MCPMachineTools.names)
    }
}
