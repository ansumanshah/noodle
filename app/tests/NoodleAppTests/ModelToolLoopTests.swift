import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// A loopback HTTP server that answers each request with the next scripted response and keeps the request bodies.
private final class ScriptedServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var script: [(status: Int, body: String)]
    private var received: [String] = []

    var bodies: [[String: Any]] {
        lock.withLock { received }.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    init(_ script: [(status: Int, body: String)]) {
        self.script = script
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        precondition(bound == 0 && listen(listener, 4) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } }
        fd = listener
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in serve() }
    }

    deinit { close(fd) }

    private func serve() {
        while true {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
            // Read headers, then exactly Content-Length bytes of body.
            while true {
                let count = read(client, &buffer, buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer[..<count])
                guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { continue }
                let head = String(decoding: data[..<split.lowerBound], as: UTF8.self).lowercased()
                let length = head.split(separator: "\r\n").first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if data.count - split.upperBound >= length {
                    lock.withLock { received.append(String(decoding: data[split.upperBound...], as: UTF8.self)) }
                    break
                }
            }
            let next = lock.withLock { script.isEmpty ? (status: 500, body: "") : script.removeFirst() }
            let reply = "HTTP/1.1 \(next.status) X\r\nContent-Type: text/event-stream\r\nContent-Length: \(next.body.utf8.count)\r\nConnection: close\r\n\r\n" + next.body
            _ = reply.utf8CString.withUnsafeBufferPointer { write(client, $0.baseAddress, $0.count - 1) }
            close(client)
        }
    }
}

@MainActor @Suite struct ModelToolLoopTests {
    private static func events(_ chunks: [String]) -> String {
        chunks.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"
    }

    private static let toolCall = events([
        #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{\"pa"}}]}}]}"#,
        #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"th\":\"a.txt\"}"}}]},"finish_reason":"tool_calls"}]}"#,
    ])
    private static let answer = events([#"{"choices":[{"delta":{"content":"It says hello."},"finish_reason":"stop"}]}"#])

    private static func endpoint(_ server: ScriptedServer) throws -> LocalModelEndpoint {
        LocalModelEndpoint(model: "m", baseURL: try #require(URL(string: "http://127.0.0.1:\(server.port)/v1")), apiKey: "k")
    }

    @Test func runsToolCallsThenAnswers() async throws {
        let server = ScriptedServer([(200, Self.toolCall), (200, Self.answer)])
        var text = "", asked: [ModelToolRequest] = []
        try await ModelPromptStream.send(messages: [.init(role: .user, content: "What is in a.txt?")], to: try Self.endpoint(server),
                                         tools: ModelTools.definitions(folders: ["/tmp"]),
                                         runTool: { asked.append($0); return "hello" }, onText: { text += $0 })
        #expect(asked == [ModelToolRequest(id: "call_1", name: "read_file", arguments: #"{"path":"a.txt"}"#)])
        #expect(text == "It says hello.")
        let bodies = server.bodies
        #expect(bodies.count == 2 && bodies[0]["tools"] != nil)
        let messages = try #require(bodies[1]["messages"] as? [[String: Any]])
        let assistant = try #require(messages.first { $0["role"] as? String == "assistant" })
        let calls = try #require(assistant["tool_calls"] as? [[String: Any]])
        #expect(calls.first?["id"] as? String == "call_1")
        let tool = try #require(messages.last)
        #expect(tool["role"] as? String == "tool" && tool["tool_call_id"] as? String == "call_1" && tool["content"] as? String == "hello")
    }

    @Test func aContextThatStopsFittingAfterAToolRanRepeatsOnlyThatRound() async throws {
        let refusal = (500, #"{"error":{"message":"Model load failed: SessionCreateFailed"}}"#)
        let server = ScriptedServer([(200, Self.toolCall), refusal, refusal, (200, Self.answer)])
        var text = "", toolRuns = 0, steps = 0
        try await ModelPromptStream.send(messages: [.init(role: .user, content: "Read it")], to: try Self.endpoint(server),
                                         tools: ModelTools.definitions(folders: ["/tmp"]),
                                         runTool: { _ in toolRuns += 1; return "hello" },
                                         smallerContext: { steps += 1; return true }, onText: { text += $0 })
        #expect(toolRuns == 1 && steps == 2 && text == "It says hello.")
        let last = try #require(server.bodies.last?["messages"] as? [[String: Any]])
        #expect(last.last?["content"] as? String == "hello")
    }

    @Test func aContextThatCannotShrinkAndARefusalAfterAToolRanAreNotRetried() async throws {
        let context = (500, #"{"error":{"message":"Model load failed: SessionCreateFailed"}}"#)
        let weights = (503, #"{"error":{"message":"Not enough free memory to load model","type":"out_of_memory"}}"#)
        for (script, smaller) in [([context], false), ([(200, Self.toolCall), weights], true)] {
            let server = ScriptedServer(script)
            do {
                try await ModelPromptStream.send(messages: [.init(role: .user, content: "Read it")], to: try Self.endpoint(server),
                                                 tools: ModelTools.definitions(folders: ["/tmp"]), runTool: { _ in "hello" },
                                                 smallerContext: { smaller }, onText: { _ in })
                Issue.record("the refusal was swallowed")
            } catch let refusal as ModelMemoryRefusal { #expect(!refusal.transient) }
        }
    }

    @Test func toolImagesFollowTheToolResultsAsOneUserMessage() async throws {
        let server = ScriptedServer([(200, Self.toolCall), (200, Self.answer)])
        var queued = ["data:image/jpeg;base64,AAAA"]
        try await ModelPromptStream.send(messages: [.init(role: .user, content: "Look")], to: try Self.endpoint(server),
                                         tools: ModelTools.definitions(folders: ["/tmp"]),
                                         runTool: { _ in "image below" }, takeImages: { defer { queued = [] }; return queued },
                                         onText: { _ in })
        let messages = try #require(server.bodies[1]["messages"] as? [[String: Any]])
        #expect(messages[messages.count - 2]["role"] as? String == "tool")
        let user = try #require(messages.last)
        let parts = try #require(user["content"] as? [[String: Any]])
        #expect(user["role"] as? String == "user" && parts.last?["type"] as? String == "image_url")
        #expect((parts.last?["image_url"] as? [String: Any])?["url"] as? String == "data:image/jpeg;base64,AAAA")
    }

    /// Output tokens add up across tool rounds; the context is the last round's prompt plus its own output.
    @Test func statsSumEveryToolRound() async throws {
        func usage(_ prompt: Int, _ completion: Int) -> String {
            #"{"choices":[],"usage":{"prompt_tokens":\#(prompt),"completion_tokens":\#(completion)}}"#
        }
        let call = Self.events([#"""
            {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c","type":"function","function":{"name":"read_f\#
            ile","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}
            """#, usage(100, 30)])
        let reply = Self.events([#"{"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}"#, usage(200, 12)])
        let server = ScriptedServer([(200, call), (200, reply)])
        var last: ModelGenerationMetrics?
        try await ModelPromptStream.send(messages: [.init(role: .user, content: "Go")], to: try Self.endpoint(server),
                                         tools: ModelTools.definitions(folders: ["/tmp"]), runTool: { _ in "r" },
                                         onText: { _ in }, onMetrics: { last = $0 })
        #expect(last?.outputTokens == 42)
        #expect(last?.promptTokens == 200)
        #expect(last?.contextTokens == 212)
    }

    @Test func retriesWithoutToolsWhenTheServerRefusesThem() async throws {
        let server = ScriptedServer([(400, #"{"error":"tools not supported"}"#), (200, Self.answer)])
        var text = ""
        try await ModelPromptStream.send(messages: [.init(role: .user, content: "Hi")], to: try Self.endpoint(server),
                                         tools: ModelTools.definitions(folders: []), runTool: { _ in "" }, onText: { text += $0 })
        #expect(text == "It says hello.")
        let bodies = server.bodies
        #expect(bodies.count == 2 && bodies[0]["tools"] != nil && bodies[1]["tools"] == nil)
    }

    @Test func stopsOfferingToolsAfterFiveRounds() async throws {
        let server = ScriptedServer(Array(repeating: (200, Self.toolCall), count: 5) + [(200, Self.answer)])
        var rounds = 0
        try await ModelPromptStream.send(messages: [.init(role: .user, content: "Loop")], to: try Self.endpoint(server),
                                         tools: ModelTools.definitions(folders: ["/tmp"]),
                                         runTool: { _ in rounds += 1; return "again" }, onText: { _ in })
        #expect(rounds == ModelTools.maximumRounds)
        #expect(server.bodies.count == 6 && server.bodies[5]["tools"] == nil)
    }
}
