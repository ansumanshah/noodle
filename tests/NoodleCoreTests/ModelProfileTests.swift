import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleModels

@Suite struct ModelProfileTests {
    private let models: Set<String> = ["qwen4", "hf.co/org/repo:UD-IQ1_S"]
    private let coding = ModelProfile(name: "coding", model: "qwen4", temperature: 0.6, topP: 0.9, topK: 20, minP: 0.05,
                                      thinking: true, system: "Be terse.")

    @Test func storeRoundTripsAndRemoves() throws {
        let root = scratchPath("profiles")
        defer { try? FileManager.default.removeItem(at: root) }
        try ModelProfiles.add(coding, reserved: models, root: root)
        #expect(ModelProfiles.load(root: root) == [coding])
        try ModelProfiles.remove("coding", root: root)
        #expect(ModelProfiles.load(root: root).isEmpty)
    }

    @Test func collisionsAndBadInputAreRefused() throws {
        let root = scratchPath("profiles")
        defer { try? FileManager.default.removeItem(at: root) }
        try ModelProfiles.add(coding, reserved: models, root: root)
        #expect(throws: ModelProfileError.self) { try ModelProfiles.add(coding, reserved: models, root: root) }
        #expect(throws: ModelProfileError.self) { try ModelProfiles.add(.init(name: "qwen4", model: "qwen4"), reserved: models, root: root) }
        #expect(throws: ModelProfileError.self) { try ModelProfiles.add(.init(name: "a:b", model: "qwen4"), reserved: models, root: root) }
        #expect(throws: ModelProfileError.self) { try ModelProfiles.add(.init(name: "hot", model: "qwen4", temperature: 5), reserved: models, root: root) }
        #expect(throws: ModelProfileError.self) { try ModelProfiles.add(.init(name: "x", model: "missing"), reserved: models, root: root) }
        #expect(ModelProfiles.load(root: root).count == 1)
    }

    @Test func requestFieldBeatsProfileBeatsModelDefault() throws {
        let body: [String: Any] = ["model": "coding", "temperature": 0.1, "messages": [["role": "user", "content": "hi"]]]
        let out = coding.apply(to: body)
        #expect(out["model"] as? String == "qwen4")
        #expect(out["temperature"] as? Double == 0.1)
        #expect(out["top_p"] as? Double == 0.9)
        #expect(out["top_k"] as? Int == 20)
        #expect(out["enable_thinking"] as? Bool == true)
        #expect((out["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == true)
        #expect((out["messages"] as? [[String: Any]])?.first?["content"] as? String == "Be terse.")
        // Unset in both: the key stays absent so the model default applies.
        #expect(ModelProfile(name: "coding", model: "qwen4").apply(to: body)["top_p"] == nil)
    }

    @Test func explicitThinkingAndSystemWin() throws {
        let body: [String: Any] = ["model": "coding", "enable_thinking": false,
                                   "messages": [["role": "system", "content": "mine"]]]
        let out = coding.apply(to: body)
        #expect(out["enable_thinking"] as? Bool == false)
        #expect((out["messages"] as? [[String: Any]])?.count == 1)
    }

    @Test func unknownProfileIsRefusedOnRemove() {
        #expect(throws: ModelProfileError(message: "no profile named nope")) {
            try ModelProfiles.remove("nope", root: scratchPath("profiles"))
        }
        #expect(ModelProfiles.resolve("nope", in: [coding]) == nil)
    }
}
