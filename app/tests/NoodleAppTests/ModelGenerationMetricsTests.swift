import Foundation
import Testing
@testable import NoodleApp
import NoodleModels

@Suite struct ModelGenerationMetricsTests {
    @Test func usageAndFinishReasonAreReadFromTheRunner() throws {
        var decoder = ModelPromptDecoder()
        let events = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"hello\"},\"finish_reason\":\"stop\"}]}\n\n"
            + "data: {\"choices\":[],\"usage\":{\"completion_tokens\":7}}\n\ndata: [DONE]\n\n"
        for byte in events.utf8 { _ = try decoder.consume(byte) }
        try decoder.finish()
        #expect(decoder.outputTokens == 7)
        #expect(decoder.finishReason == "stop")
        let metrics = ModelGenerationMetrics(timeToFirstToken: 0.2, elapsed: 2, outputTokens: decoder.outputTokens)
        #expect(metrics.timeToFirstToken == 0.2)
        #expect(metrics.tokensPerSecond == 3.5)
    }

    @Test func statsLineShowsModelSpeedContextAndCache() {
        let done = ModelGenerationMetrics(timeToFirstToken: 0.5, elapsed: 4.5, outputTokens: 200, cachedTokens: 3000, promptTokens: 3100,
                                          serverPromptPerSecond: 200)
        // 3000 cached tokens at the server's own 200 a second.
        #expect(done.secondsSavedByCache == 15)
        #expect(done.statsLine(model: "Qwen", streaming: false, contextLimit: 32_000)
                == "Qwen · 50 tok/s · 3.3k of 32k · read from cache, saved 15.0 s")
        let live = ModelGenerationMetrics(timeToFirstToken: 1, elapsed: 3, streamedChunks: 80)
        #expect(live.liveTokensPerSecond == 40)
        #expect(live.statsLine(model: nil, streaming: true, contextLimit: nil) == "40 tok/s")
        #expect(ModelGenerationMetrics.contextText(used: 850, limit: nil) == "850 tokens")
        #expect(ModelGenerationMetrics.contextText(used: 12_400, limit: 131_072) == "12k of 128k")
    }

    @Test func cacheSavingNeedsTheServersOwnReadingSpeed() {
        // One fresh token says nothing about the reading rate.
        #expect(ModelGenerationMetrics(timeToFirstToken: 30, elapsed: 31, cachedTokens: 5000, promptTokens: 5001,
                                       serverPromptPerSecond: 1).secondsSavedByCache == nil)
        // mlx-serve gives no rate. Reloading the model took most of these 8 s, so they are not 240 s saved.
        let reloaded = ModelGenerationMetrics(timeToFirstToken: 8, elapsed: 12, outputTokens: 80, cachedTokens: 3000, promptTokens: 3100)
        #expect(reloaded.secondsSavedByCache == nil)
        #expect(reloaded.statsLine(model: nil, streaming: false, contextLimit: nil).hasSuffix("read from cache"))
    }

    @Test func llamaServerTimingsReportCachedTokens() throws {
        var decoder = ModelPromptDecoder()
        for byte in "data: {\"choices\":[],\"timings\":{\"cache_n\":512},\"usage\":{\"prompt_tokens\":600}}\n\ndata: [DONE]\n\n".utf8 { _ = try decoder.consume(byte) }
        #expect(decoder.cachedTokens == 512 && decoder.promptTokens == 600)
    }

    @Test func lengthFinishReasonIsDetectable() throws {
        var decoder = ModelPromptDecoder()
        for byte in "data: {\"choices\":[{\"delta\":{\"content\":\"cut\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n".utf8 {
            _ = try decoder.consume(byte)
        }
        try decoder.finish()
        #expect(decoder.finishReason == "length")
        #expect(ModelPromptStream.lengthNotice.contains("length limit"))
    }

    @Test func absentOrInvalidTokenUsageNeverBecomesAnEstimate() throws {
        var decoder = ModelPromptDecoder()
        for byte in "data: {\"choices\":[{\"delta\":{\"content\":\"A long answer is not a token count.\"}}]}\n\ndata: [DONE]\n\n".utf8 {
            _ = try decoder.consume(byte)
        }
        try decoder.finish()
        #expect(decoder.outputTokens == nil)
        #expect(ModelGenerationMetrics(elapsed: 1).tokensPerSecond == nil)
        #expect(ModelGenerationMetrics(elapsed: 0, outputTokens: 5).tokensPerSecond == nil)
        #expect(ModelGenerationMetrics(elapsed: 1, outputTokens: -1).outputTokens == nil)
        #expect(ModelGenerationMetrics(timeToFirstToken: .nan, elapsed: .infinity).timeToFirstToken == nil)
    }

    @Test func requestIncludesAllMessagesAndAsksForStreamUsage() throws {
        let endpoint = LocalModelEndpoint(model: "local", baseURL: URL(string: "http://127.0.0.1:11345/v1")!, apiKey: "fixture-key")
        let request = try ModelPromptStream.request(messages: [
            .init(role: .user, content: "First question"), .init(role: .assistant, content: "First answer"),
            .init(role: .user, content: "Follow-up"),
        ], to: endpoint)
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((object["messages"] as? [[String: String]])?.map { $0["role"] } == ["user", "assistant", "user"])
        #expect((object["stream_options"] as? [String: Bool])?["include_usage"] == true)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
    }

    /// At 15-25 tok/s a long reply streams for minutes; only the idle timeout may end it.
    @Test func longRepliesAreNotCutByAWholeTransferCap() throws {
        let endpoint = LocalModelEndpoint(model: "local", baseURL: URL(string: "http://127.0.0.1:11345/v1")!, apiKey: "k")
        #expect(ModelPromptStream.sessionConfiguration().timeoutIntervalForResource >= 3_600)
        #expect(try ModelPromptStream.request("hi", to: endpoint).timeoutInterval == 90)
    }
}
