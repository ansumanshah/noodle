import Foundation
import Testing
@testable import NoodleApp

/// A server in memory: answers the handshake, one page of tools at a time, and `tools/call`.
actor FakeMCP: MCPTransport {
    private(set) var received: [[String: String]] = []
    private var lines: [Data] = []
    private var waiter: CheckedContinuation<Data?, Never>?
    private var closed = false
    var silent = false

    func hush() { silent = true }
    func send(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        received.append(["method": method, "name": params["name"] as? String ?? ""])
        guard let id = message["id"] as? Int, !(silent && method == "tools/call") else { return }
        let result = switch method {
        case "initialize": #"{"protocolVersion":"2025-06-18","capabilities":{}}"#
        case "tools/list" where params["cursor"] == nil: #"{"tools":[{"name":"echo","description":"Echoes","inputSchema":{"type":"object"}}],"nextCursor":"2"}"#
        case "tools/list": #"{"tools":[{"name":"fail","description":"Fails"}]}"#
        default: params["name"] as? String == "fail" ? #"{"isError":true,"content":[{"type":"text","text":"no luck"}]}"# : #"{"content":[{"type":"text","text":"hello"}]}"#
        }
        push(Data(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#.utf8))
    }
    private func push(_ line: Data) { if let waiter { self.waiter = nil; waiter.resume(returning: line) } else { lines.append(line) } }
    func receive() async -> Data? {
        if !lines.isEmpty { return lines.removeFirst() }
        if closed { return nil }
        return await withCheckedContinuation { waiter = $0 }
    }
    func close() { closed = true; waiter?.resume(returning: nil); waiter = nil }
    var isClosed: Bool { closed }
}

actor FakeToolRunner: ToolServerRunner {
    private(set) var downloads = 0, starts = 0, forgotten = 0
    private(set) var last: FakeMCP?
    private(set) var values: [String: String] = [:]
    private var cleaned = false
    /// Someone pruned the image or the package volume.
    func clean() { cleaned = true }
    func isDownloaded(_ server: ToolServer) -> Bool { !cleaned }
    func download(_ server: ToolServer, progress: @escaping @Sendable (String) -> Void) { downloads += 1; cleaned = false }
    func removeContainers(_ server: ToolServer) {}
    func start(_ server: ToolServer, values: [String: String], log: @escaping @Sendable (String) -> Void) -> any MCPTransport {
        starts += 1
        self.values = values
        log("using key \(values["KEY"] ?? "")")
        let made = FakeMCP()
        last = made
        return made
    }
    func forget(_ server: ToolServer) { forgotten += 1 }
}

@MainActor @Suite struct ToolServersStoreTests {
    private func home() -> URL { testFolder.appendingPathComponent("tools-\(UUID().uuidString)") }
    private func draft(_ name: String = "demo") -> ToolServerDraft {
        ToolServerDraft(server: ToolServer(name: name, source: .npm, image: "node", command: ["pkg"], variables: ["KEY"]), values: ["KEY": "secret-value"])
    }

    @Test func aServerIsKeptAndItsSecretIsNot() async throws {
        let home = home(), runner = FakeToolRunner()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = ToolServersStore(home: home, runner: runner, secrets: .memory())
        await store.put(draft())
        let server = try #require(store.servers.first)
        #expect(store.phase(server.id) == .running && server.tools.map(\.name) == ["echo", "fail"] && server.downloaded)
        #expect(await runner.values == ["KEY": "secret-value"])
        let saved = try String(contentsOf: home.appendingPathComponent("models/tools.json"), encoding: .utf8)
        #expect(!saved.contains("secret-value"))
        try await reached { store.logs[server.id]?.last?.hasPrefix("using") == true }
        #expect(store.logs[server.id]?.last == "using key ••••••")
        // The next launch offers the tools without starting anything.
        #expect(ToolServersStore(home: home, runner: runner, secrets: .memory()).definitions.count == 2)
        await store.remove(server.id)
        #expect(store.servers.isEmpty)
        #expect(await runner.forgotten == 1)
    }

    @Test func aMissingValueIsSaidAndNothingStarts() async {
        let runner = FakeToolRunner()
        let store = ToolServersStore(home: nil, runner: runner, secrets: .memory())
        var draft = draft()
        draft.values = [:]
        await store.put(draft)
        guard case .failed(let reason) = store.phase(draft.server.id) else { Issue.record("it started"); return }
        #expect(reason.contains("KEY"))
        #expect(await runner.starts == 0)
    }

    @Test func itStopsWhenIdleAndStartsAgainForACall() async throws {
        let runner = FakeToolRunner()
        let store = ToolServersStore(home: nil, runner: runner, secrets: .memory(), idle: .zero)
        await store.put(draft())
        let id = try #require(store.servers.first?.id)
        try await reached { store.phase(id) == .stopped }
        #expect(try await store.call(id, "echo", arguments: "{}").text == "hello")
        #expect(await runner.starts == 2)
        #expect(await runner.downloads == 1)
    }

    @Test func cleanedUpPackagesAreDownloadedAgain() async throws {
        let runner = FakeToolRunner()
        let store = ToolServersStore(home: nil, runner: runner, secrets: .memory())
        await store.put(draft())
        let id = try #require(store.servers.first?.id)
        await store.stop(id)
        await runner.clean()
        #expect(try await store.call(id, "echo", arguments: "{}").text == "hello")
        #expect(await runner.downloads == 2)
    }

    @Test func aServerThatDiesIsStoppedAndTheNextCallStartsIt() async throws {
        let runner = FakeToolRunner()
        let store = ToolServersStore(home: nil, runner: runner, secrets: .memory())
        await store.put(draft())
        let id = try #require(store.servers.first?.id)
        await runner.last?.close()
        try await reached { store.phase(id) == .stopped }
        #expect(try await store.call(id, "echo", arguments: "{}").text == "hello")
    }

    @Test func aListThatCannotBeReadIsNeverWrittenOver() async throws {
        let home = home(), file = home.appendingPathComponent("models/tools.json")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a list".utf8).write(to: file)
        let store = ToolServersStore(home: home, runner: FakeToolRunner(), secrets: .memory())
        #expect(store.problem != nil)
        store.problem = nil
        await store.put(draft())
        #expect(try String(contentsOf: file, encoding: .utf8) == "not a list" && store.problem != nil)
    }

    @Test func twoServersNeverShareAToolName() async throws {
        let store = ToolServersStore(home: nil, runner: FakeToolRunner(), secrets: .memory())
        await store.put(draft("google-workspace-mcp-server"))
        await store.put(draft("google-workspace-mcp-server"))
        let names = store.definitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        #expect(Set(names).count == 4 && names.allSatisfy { $0.count <= 64 })
        #expect(Set(names.compactMap { store.tool(named: $0)?.server.id }).count == 2)
    }

    @Test func alwaysOnAnOldCardAllowsNothingForTheNewSetup() async throws {
        let store = ToolServersStore(home: nil, runner: FakeToolRunner(), secrets: .memory())
        await store.put(draft())
        let session = ModelToolSession()
        session.servers = store
        let run = Task { await session.run(.init(id: "1", name: "demo__echo", arguments: "{}"), context: .init(folders: ["/a"])) }
        try await reached { session.pendingApproval != nil }
        var changed = try #require(store.servers.first)
        changed.network = .internet
        await store.put(ToolServerDraft(server: changed, values: ["KEY": "secret-value"]))
        session.decide(.always)
        #expect(await run.value.contains("nothing was run"))
        #expect(store.rules.rules.isEmpty)
    }

    @Test(arguments: ["null", "\"ok\"", "7", "{\"a\":1}"]) func anyStructuredAnswerIsSafe(_ value: String) throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data("{\"content\":[],\"structuredContent\":\(value)}".utf8)) as? [String: Any])
        #expect(MCPConnection.result(object).text == (value.hasPrefix("{") ? value : ""))
    }

    @Test func aRemovedOrHiddenToolCannotRun() async throws {
        let store = ToolServersStore(home: nil, runner: FakeToolRunner(), secrets: .memory())
        await store.put(draft())
        let id = try #require(store.servers.first?.id)
        #expect(store.tool(named: "demo__echo") != nil)
        store.change(id) { $0.hidden = ["echo"] }
        #expect(store.tool(named: "demo__echo") == nil && store.definitions.count == 1)
        store.change(id) { $0.on = false }
        #expect(store.definitions.isEmpty)
    }

    @Test func aCallThatTakesTooLongIsCancelledOnTheServer() async throws {
        let pipe = FakeMCP()
        let connection = MCPConnection(pipe)
        try await connection.open(version: "1", timeout: .seconds(5))
        await pipe.hush()
        await #expect(throws: ToolServerProblem.self) { try await connection.call("echo", arguments: "{}", timeout: .milliseconds(20)) }
        try await reached { await pipe.received.last?["method"] == "notifications/cancelled" }
        await connection.close()
        #expect(await pipe.isClosed)
    }

    @Test func chatAsksOnceAndRemembersAlwaysPerFolder() async throws {
        let store = ToolServersStore(home: nil, runner: FakeToolRunner(), secrets: .memory())
        await store.put(draft())
        let session = ModelToolSession()
        session.servers = store
        func call(_ tool: String, _ folder: String, _ answer: ModelToolApproval.Decision?) async throws -> String {
            let request = ModelToolRequest(id: "1", name: "demo__\(tool)", arguments: "{}")
            let run = Task { await session.run(request, context: .init(folders: [folder])) }
            if let answer {
                try await reached { session.pendingApproval != nil }
                #expect(session.pendingApproval?.server == "demo")
                session.decide(answer)
            }
            return await run.value
        }
        #expect(try await call("echo", "/a", .deny) == "The user did not allow this tool call.")
        #expect(try await call("echo", "/a", .once) == "hello")
        #expect(try await call("echo", "/a", .always) == "hello")
        #expect(try await call("echo", "/a", nil) == "hello")
        #expect(try await call("echo", "/b", .deny).contains("did not allow"))
        #expect(try await call("fail", "/a", .once) == "Error: no luck")
    }
}

@Suite struct DockerFramesTests {
    @Test func framesAndLinesSurviveAnySplit() {
        var bytes = Data()
        for (stream, text) in [(1, "{\"a\":1}\n{\"b\""), (2, "warn\n"), (1, ":2}\n")] {
            bytes += Data([UInt8(stream), 0, 0, 0, 0, 0, 0, UInt8(text.utf8.count)]) + Data(text.utf8)
        }
        for size in 1...bytes.count {
            var frames = DockerFrames(), lines = LineBuffer(limit: 100), found: [String] = [], errors = 0
            for start in stride(from: 0, to: bytes.count, by: size) {
                frames.add(bytes[start..<min(start + size, bytes.count)])
                while let frame = frames.next() {
                    if frame.isError { errors += 1 } else { found += lines.add(frame.payload).map { String(decoding: $0, as: UTF8.self) } }
                }
            }
            #expect(found == ["{\"a\":1}", "{\"b\":2}"] && errors == 1)
        }
    }

    @MainActor @Test func endlessPrintingKeepsOnlyTheNewestLines() async throws {
        var looks = 0
        let queue = LineQueue(limit: 10) { looks += 1 }
        for line in 0..<5_000 { queue.add("\(line)") }
        try await reached { looks != 0 }
        #expect(looks == 1 && queue.take().last == "4999" && queue.take().isEmpty)
    }

    @Test func aLineOverTheLimitIsDropped() {
        var lines = LineBuffer(limit: 4)
        #expect(lines.add(Data("123456\nok\n".utf8)) == [Data("ok".utf8)])
    }
}
