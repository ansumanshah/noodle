import Foundation
import Testing
@testable import NoodleApp
import NoodleModels

@Suite struct ModelReasoningTests {
    private let open = ModelReasoning.open, close = ModelReasoning.close

    @Test func splitsMarkedAndTaggedReasoningFromTheAnswer() {
        let marked = ModelReasoning(open + "add them" + close + "408")
        #expect(marked.reasoning == "add them" && marked.answer == "408" && !marked.thinking)
        let tagged = ModelReasoning("<think>\nadd them\n</think>\n\n408")
        #expect(tagged.reasoning == "add them" && tagged.answer == "408")
        // The template opened the block in the prompt.
        #expect(ModelReasoning("add them\n</think>\n408").answer == "408")
        #expect(ModelReasoning("<think>still").thinking)
        #expect(ModelReasoning("<thi").answer.isEmpty)
        // A tag quoted inside a sentence is text.
        #expect(ModelReasoning("Close it with </think> like this").answer == "Close it with </think> like this")
        let rounds = ModelReasoning(open + "one" + close + "Looking. " + open + "two" + close + "Done")
        #expect(rounds.reasoning == "one\n\ntwo" && rounds.answer == "Looking. Done")
    }

    @Test func decoderWrapsReasoningContent() throws {
        var decoder = ModelPromptDecoder()
        var text = ""
        let events = [#"{"choices":[{"delta":{"reasoning_content":"hm"}}]}"#, #"{"choices":[{"delta":{"content":"yes"}}]}"#]
        for byte in events.map({ "data: \($0)\n\n" }).joined().utf8 { text += try decoder.consume(byte) ?? "" }
        #expect(text == open + "hm" + close + "yes")
        #expect(decoder.closeReasoning() == nil)
    }

    @Test func historyNeverSendsReasoningBack() {
        let chat = ModelConversation(messages: [.init(role: .user, content: "hi"),
                                                .init(role: .assistant, content: "<think>secret</think>hello", state: .completed)])
        let exported = ModelChatExport.markdown(chat)
        #expect(exported.contains("hello") && !exported.contains("secret"))
        let body = try? LocalModelChat.body(model: "m", messages: chat.requestMessages(fitting: "next"))
        let sent = body.map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(sent.contains("hello") && !sent.contains("secret"))
    }

    @Test @MainActor func titleCountsSecondsAndTheBlockClosesWhenTheAnswerStarts() {
        #expect(ModelReasoning.title(thinking: true, seconds: 12.7) == "Thinking… 12 s")
        #expect(ModelReasoning.title(thinking: false, seconds: nil) == "Thought")
        var live = ModelLiveReasoning(text: "x", thinking: true)
        #expect(live.isOpen([]))
        live.thinking = false
        #expect(!live.isOpen([]))
        #expect(live.isOpen([ModelReasoningText.liveKey(thinking: false)]))
    }
}

@Suite struct ModelLoadTests {
    /// The `loaded` event is the shape llama.cpp b13171 sent. The `loading` events are built from its server source:
    /// no capture of one yet.
    @Test func llamaEventsGiveAFractionThenTheGPUStage() {
        func event(_ value: Double) -> String {
            #"data: {"event":"status_change","data":{"status":"loading","progress":{"current":"text_model","value":\#(value)}}}"# + "\n\n"
        }
        #expect(LocalModelLoad.fromEvents(event(0.62)) == .init(stage: .reading, fraction: 0.62))
        #expect(LocalModelLoad.fromEvents(event(1)) == .init(stage: .preparing))
        #expect(LocalModelLoad.fromEvents(#"data: {"model":"m.gguf","event":"status_change","data":{"info":{},"status":"loaded"}}"#) == nil)
        #expect(LocalModelLoad.fromEvents("") == nil)
    }

    /// Lines as mlx-serve 26.12.3 logged them loading `qwen3-0.6b-mlx`, then the `gemma4` GGUF.
    @Test(arguments: [
        ("[preflight] weights ~0.31 GB, available 7.47 GB\nLoading model.safetensors...\n",
         "Loaded 704 weights from 1 file(s)\n", "[registry] model id=qwen3-0-6b-mlx ready (0.31 GB resident)\n"),
        ("[llama] opening engine: /models/gemma/model.gguf\nload: '</s>' is a normal token here, removing it from EOG list\n",
         "[llama] engine ready (EOS=1, n_vocab=262144)\n", "[registry] model id=gemma ready (3.12 GB resident)\n"),
    ])
    func mlxServeLogGivesStagesWithoutNumbers(reading: String, preparing: String, ready: String) {
        #expect(LocalModelLoad.fromLog(reading) == .init(stage: .reading))
        #expect(LocalModelLoad.fromLog(reading + preparing) == .init(stage: .preparing))
        #expect(LocalModelLoad.fromLog(reading + preparing + ready) == nil)
    }

    @Test func stageLine() {
        #expect(LocalModelLoad(stage: .reading, fraction: 0.62).line(bytes: 9_800_000_000) == "Reading weights 6.1 of 9.8 GB")
        #expect(LocalModelLoad(stage: .reading).line(bytes: 9_800_000_000) == "Reading weights")
        #expect(LocalModelLoad(stage: .preparing).line(bytes: nil) == "Preparing GPU")
    }
}

@Suite struct ModelSpeedTests {
    private let qwen = LocalModel(id: "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S", name: "Qwen 4", bytes: 9_800_000_000,
                                  installed: true, downloadable: true)

    @Test func speedsPersistPerModelAndMac() throws {
        let home = testFolder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        var speeds = ModelSpeeds(home: home, mac: "Apple M4|16")
        speeds.record(.init(tokensPerSecond: 11, cpuMoELayers: 99, expertLayers: 40), model: qwen.id)
        speeds.record(.init(tokensPerSecond: 0), model: "other")
        #expect(ModelSpeeds(home: home, mac: "Apple M4|16")[qwen.id]?.tokensPerSecond == 11)
        #expect(ModelSpeeds(home: home, mac: "Apple M4|32")[qwen.id] == nil)
        #expect(ModelSpeeds(home: home, mac: "Apple M4|16")["other"] == nil)
    }

    @Test func setupShowsOnlyMeasuredSpeed() {
        let stopped = LocalModelStatus(phase: .stopped)
        let fresh = ModelBestSetup.make(qwen, live: stopped, record: nil, memory: 16 << 30)
        #expect(fresh.quant == "UD-IQ1_S" && fresh.context == "32k")
        #expect(fresh.split == "Chosen at start from free memory")
        #expect(fresh.speed == "Not measured yet. Send a message to measure it.")
        let measured = ModelBestSetup.make(qwen, live: stopped,
                                           record: .init(tokensPerSecond: 11.4, contextTokens: 32768, cpuMoELayers: 12, expertLayers: 40),
                                           memory: 16 << 30)
        #expect(measured.split == "28 of 40 layers on GPU" && measured.speed == "11 tok/s, measured on this Mac")
    }

    @Test func quantComesFromTheTagOrName() {
        func model(_ id: String, _ name: String) -> LocalModel { .init(id: id, name: name, bytes: 1, installed: true, downloadable: true) }
        #expect(ModelBestSetup.quant(model("qwen3-0.6b-mlx", "Qwen 3 0.6B · 4-bit")) == "4-bit")
        #expect(ModelBestSetup.quant(model("gemma4", "Gemma 4 E2B")) == nil)
    }
}

@Suite @MainActor struct ModelChatStatusTests {
    /// The model often writes a line before it asks to run something.
    @Test func aQuestionForThePersonComesBeforeResponding() {
        func text(_ state: ModelPromptResponse.State, asking: Bool) -> String {
            String(localized: ModelChatGenerationStatus.status(state, waitingForMemory: false, asking: asking))
        }
        #expect(text(.receiving, asking: true) == "Waiting for your OK…")
        #expect(text(.receiving, asking: false) == "Responding…")
        #expect(text(.cancelling, asking: true) == "Cancelling response…")
    }
}
