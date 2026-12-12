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
        let done = ModelGenerationMetrics(timeToFirstToken: 0.5, elapsed: 4.5, outputTokens: 200, cachedTokens: 3000, promptTokens: 3100)
        // 3000 cached tokens at the rate of the 100 read in 0.5 s: 15 s saved.
        #expect(done.secondsSavedByCache == 15)
        #expect(done.statsLine(model: "Qwen", streaming: false, contextLimit: 32_000)
                == "Qwen · last reply 44 tok/s · 3.3k of 32k · read from cache, saved 15.0 s")
        let live = ModelGenerationMetrics(timeToFirstToken: 1, elapsed: 3, streamedChunks: 80)
        #expect(live.liveTokensPerSecond == 40)
        #expect(live.statsLine(model: nil, streaming: true, contextLimit: nil) == "40 tok/s")
        #expect(ModelGenerationMetrics.contextText(used: 850, limit: nil) == "850 tokens")
        #expect(ModelGenerationMetrics.contextText(used: 12_400, limit: 131_072) == "12k of 131k")
    }

    @Test func cacheSavingIgnoresTinyUncachedTailsAndUsesThisRoundsPrefill() {
        // One fresh token after 30 s says nothing about the prefill rate.
        #expect(ModelGenerationMetrics(timeToFirstToken: 30, elapsed: 31, cachedTokens: 5000, promptTokens: 5001).secondsSavedByCache == nil)
        // Time to first word counts earlier rounds; the saving uses this round's own prefill.
        let later = ModelGenerationMetrics(timeToFirstToken: 40, elapsed: 45, cachedTokens: 3000, promptTokens: 3100, prefillSeconds: 0.5)
        #expect(later.secondsSavedByCache == 15)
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
