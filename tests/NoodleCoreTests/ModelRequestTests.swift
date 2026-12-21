import Foundation
import Testing
@testable import NoodleCore

@Suite struct ModelRequestTests {
    @Test func ringKeepsTheNewestAndIgnoresEvictedUpdates() {
        let log = ModelRequestLog(capacity: 2)
        let ids = (0..<3).map { log.add(ModelRequest(started: Double($0), client: "c", route: "/v1/messages")) }
        log.update(ids[0]) { $0.status = .failed }
        log.update(ids[2]) { $0.status = .done }
        #expect(log.snapshot().map(\.id) == [ids[2], ids[1]])
        #expect(log.snapshot().map(\.status) == [.done, .running])
    }

    @Test(arguments: [
        ("claude-cli/2.1 (external, cli)", "Claude Code"), ("Cursor/1.7", "Cursor"), ("curl/8.7.1", "curl"),
        ("my-tool/1.0", "my-tool/1.0"), ("", "Unknown client"),
    ])
    func clientsAreNamed(agent: String, name: String) {
        #expect(ModelRequestClient.name(userAgent: agent) == name)
    }

    @Test func containerCallsSaySo() {
        #expect(ModelRequestClient.name(userAgent: "curl/8", container: true) == "Container · curl")
        #expect(ModelRequestClient.name(userAgent: nil, container: true) == "Container")
    }

    private func run(_ request: String, _ response: String, piece: Int) -> [ModelRequest] {
        let log = ModelRequestLog()
        let tap = ModelRequestHTTPTap(log: log)
        for chunk in stride(from: 0, to: request.utf8.count, by: piece) {
            tap.fromClient(Data(Array(request.utf8)[chunk..<min(chunk + piece, request.utf8.count)]))
        }
        for chunk in stride(from: 0, to: response.utf8.count, by: piece) {
            tap.fromServer(Data(Array(response.utf8)[chunk..<min(chunk + piece, response.utf8.count)]))
        }
        tap.close()
        return log.snapshot()
    }

    private func post(_ path: String, _ body: String) -> String {
        "POST \(path) HTTP/1.1\r\nHost: models.noodle.local\r\nUser-Agent: claude-cli/2\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    private func chunked(_ parts: [String]) -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n"
            + parts.map { "\(String($0.utf8.count, radix: 16))\r\n\($0)\r\n" }.joined() + "0\r\n\r\n"
    }

    @Test(arguments: [7, 4096])
    func streamedAnthropicReplyThenAFailureOnOneConnection(piece: Int) throws {
        let stream = chunked([
            "data: {\"type\":\"message_start\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":120,\"output_tokens\":1}}}\n\n",
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"hi\"}}\n\n",
            "data: {\"type\":\"message_delta\",\"usage\":{\"input_tokens\":20,\"output_tokens\":5,\"cache_read_input_tokens\":100}}\n\n",
        ])
        let body = "{\"error\":{\"message\":\"SECRET\",\"type\":\"not_found_error\"}}"
        let refusal = "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let rows = run(post("/v1/messages?beta=true", "{\"model\":\"m\",\"messages\":[]}") + post("/v1/chat/completions", "{\"model\":\"x\"}"),
                       stream + refusal, piece: piece)
        try #require(rows.count == 2)
        let (failed, done) = (rows[0], rows[1])
        #expect(done.status == .done && done.client == "Claude Code" && done.route == "/v1/messages" && done.model == "m")
        #expect(done.promptTokens == 120 && done.outputTokens == 5 && done.cachedTokens == 100)
        #expect(done.firstTokenSeconds != nil && done.totalSeconds != nil)
        #expect(failed.status == .failed && failed.httpStatus == 404 && failed.error == "not_found_error" && failed.model == "x")
    }

    @Test func timingsWinAndNoTextIsKept() throws {
        let body = """
        {"choices":[{"message":{"content":"SECRET REPLY"}}],"usage":{"prompt_tokens":9,"completion_tokens":3},\
        "timings":{"prompt_n":10,"cached_n":0,"predicted_n":4,"predicted_per_second":25.5}}
        """
        let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let row = try #require(run(post("/v1/chat/completions", "{\"prompt\":\"SECRET PROMPT\",\"model\":\"m\"}"), response, piece: 11).first)
        #expect(row.promptTokens == 10 && row.outputTokens == 4 && row.cachedTokens == 0 && row.tokensPerSecond == 25.5)
        #expect(!String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains("SECRET"))
    }

    @Test(arguments: [
        #"{"detail":[{"input":{"messages":[{"content":"SECRET"}]}}]}"#,
        #"{"error":{"message":"SECRET","code":"SECRET quoted back"}}"#,
        #"{"error":"SECRET"}"#, "SECRET",
    ])
    func refusalsKeepNoneOfTheBody(body: String) throws {
        let response = "HTTP/1.1 422 Unprocessable Entity\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let row = try #require(run(post("/v1/chat/completions", "{}"), response, piece: 13).first)
        #expect(row.status == .failed && row.httpStatus == 422)
        #expect(!String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains("SECRET"))
    }

    @Test func nothingAfterAProtocolSwitchIsReadAsHTTP() {
        let upgrade = "GET /v1/realtime HTTP/1.1\r\nUpgrade: websocket\r\n\r\n"
        let reply = "HTTP/1.1 101 Switching Protocols\r\n\r\n"
        let log = ModelRequestLog()
        let tap = ModelRequestHTTPTap(log: log)
        tap.fromClient(Data(upgrade.utf8))
        tap.fromServer(Data(reply.utf8))
        tap.fromClient(Data(post("/v1/chat/completions", "{}").utf8))
        tap.close()
        #expect(log.snapshot().isEmpty)
    }

    @Test func listingModelsIsNotLoggedAndAHangUpFails() throws {
        let get = "GET /v1/models HTTP/1.1\r\n\r\n"
        #expect(run(get, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}", piece: 64).isEmpty)
        let row = try #require(run(post("/v1/chat/completions", "{}"), "", piece: 64).first)
        #expect(row.status == .failed && row.error != nil)
    }
}
