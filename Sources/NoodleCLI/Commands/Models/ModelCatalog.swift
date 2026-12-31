import Foundation
import NoodleModels

/// Immutable model inputs. Runtime selection belongs to the model, not a global setting.
enum ModelCatalog {
    struct File: Sendable {
        let name: String
        let bytes: UInt64
        let sha256: String
    }
    struct Entry: Sendable {
        let name: String
        let backend: LocalModelBackend
        let baseURL: String
        let files: [File]
        var kind: LocalModelKind = .chat
        /// SPDX identifier of the weights' license, shown before a download and used for third-party notices.
        var license: String = ""
        /// Installed memory below which the catalog does not offer the model.
        var minimumMemory: UInt64 = 0
        /// What the loaded model keeps resident when less than the download (a table that stays on disk).
        var residentBytes: UInt64?
        var bytes: UInt64 { files.reduce(0) { $0 + $1.bytes } }
        /// Links the pack's own license file at the pinned revision, else the standard text.
        var terms: ModelLicense? {
            guard !license.isEmpty else { return nil }
            if license == "OpenMDW-1.1" { return ModelLicense(id: license, url: URL(string: "https://openmdw.ai/license/1-1/")) }
            let file = files.first { $0.name == "LICENSE" || $0.name == "LICENSE.md" }
            // One that is no standard license has no page at SPDX, so it is read where the weights come from.
            let name = file?.name ?? (license.hasPrefix("LicenseRef-") ? "LICENSE" : nil)
            let page = name.map { baseURL.replacingOccurrences(of: "/resolve/", with: "/blob/") + $0 }
            return ModelLicense(id: license, url: URL(string: page ?? "https://spdx.org/licenses/\(license).html"))
        }
    }

    /// A pinned Hugging Face entry pulls at its catalog revision, never the moving Hub branch.
    static func huggingFaceReceipt(_ id: String) throws -> LocalModelHuggingFace.Receipt? {
        guard id.hasPrefix("hf.co/"), let pin = entries[id], let first = pin.files.first,
              let revision = pin.baseURL.split(separator: "/").last else { return nil }
        let files = pin.files.map { LocalModelHuggingFace.Shard(filename: $0.name, sha256: $0.sha256, bytes: $0.bytes) }
        let shards = files.filter { !$0.filename.hasPrefix("mmproj") }
        return try LocalModelHuggingFace.Receipt(logicalID: id, revision: String(revision), filename: first.name,
                                                 sha256: first.sha256, bytes: first.bytes, shards: shards.count > 1 ? shards : nil,
                                                 projector: files.first { $0.filename.hasPrefix("mmproj") })
    }

    static let qwenRevision = "73e3e38d981303bc594367cd910ea6eb48349da8"
    /// Every pinned model by id: the language models here, the speech, image and video models and the large ones in extensions.
    static let entries: [String: Entry] = chatEntries
        .merging(mediaEntries) { first, _ in first }
        .merging(largeEntries) { first, _ in first }

    private static let chatEntries: [String: Entry] = [
        "gemma4": Entry(name: "Gemma 4 E2B", backend: .llamaCPP,
            baseURL: "https://huggingface.co/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/347eef722ec7f151f37d1ef0b5c7c77d8de4efcb/",
            files: [File(name: "gemma-4-E2B_q4_0-it.gguf", bytes: 3_349_516_256,
                         sha256: "sha256:fa401b55b07ee70a54c6dae3903c783a6e65064312529ea57175cb5f8dec6634")], license: "Apache-2.0"),
        "qwen3-0.6b-mlx": Entry(name: "Qwen 3 0.6B · 4-bit", backend: .mlx,
            baseURL: "https://huggingface.co/mlx-community/Qwen3-0.6B-4bit/resolve/\(qwenRevision)/",
            files: [
                File(name: "added_tokens.json", bytes: 707, sha256: "sha256:c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
                File(name: "config.json", bytes: 937, sha256: "sha256:15d3ac26c043ae477273ed5802ee0f0b33bb14f18c9d3dd70910c02d906e3f1f"),
                File(name: "merges.txt", bytes: 1671853, sha256: "sha256:8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
                File(name: "model.safetensors", bytes: 335450584, sha256: "sha256:392e8d466d56100ada00eb82031fb854297fc9e389b7d303eba3af114e87bce2"),
                File(name: "model.safetensors.index.json", bytes: 49731, sha256: "sha256:7b294141456f6904936db03c00bca50fb5f6198f652fe8483f9cd2a1018accfb"),
                File(name: "special_tokens_map.json", bytes: 613, sha256: "sha256:76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
                File(name: "tokenizer.json", bytes: 11422654, sha256: "sha256:aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
                File(name: "tokenizer_config.json", bytes: 9706, sha256: "sha256:253153d0738ceb4c668d2eff957714dd2bea0b56de772a9fdccd96cbf517e6a0"),
                File(name: "vocab.json", bytes: 2776833, sha256: "sha256:ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
            ], license: "Apache-2.0"),
        "qwen3.5-2b": Entry(name: "Qwen 3.5 2B · 4-bit", backend: .mlx,
            baseURL: "https://huggingface.co/mlx-community/Qwen3.5-2B-MLX-4bit/resolve/93760be4f1f69842a46bc13dbdc0f19e291392a3/",
            files: [
                File(name: "chat_template.jinja", bytes: 7755, sha256: "sha256:273d8e0e683b885071fb17e08d71e5f2a5ddfb5309756181681de4f5a1822d80"),
                File(name: "config.json", bytes: 3113, sha256: "sha256:beb7fc5a6e0405fe332821cf1a8ef7b69bb390a8c8933171647de5579debf949"),
                File(name: "model.safetensors", bytes: 1722271785, sha256: "sha256:713fe7e5d3c3965f7106b0d0ee17615f7869c23c8d327996df8c1196fbcf07d5"),
                File(name: "model.safetensors.index.json", bytes: 81722, sha256: "sha256:8294c05cca7d53a6c33e3db2b379539bd296d054e0b689711b16b6ac93c7e49d"),
                File(name: "preprocessor_config.json", bytes: 390, sha256: "sha256:27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516"),
                File(name: "processor_config.json", bytes: 1300, sha256: "sha256:14932921ca485d458a04dafd8069fbb0a4505622a48208d19ed247115801385b"),
                File(name: "tokenizer_config.json", bytes: 1139, sha256: "sha256:e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
                File(name: "tokenizer.json", bytes: 19989343, sha256: "sha256:87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
                File(name: "video_preprocessor_config.json", bytes: 385, sha256: "sha256:7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13"),
                File(name: "vocab.json", bytes: 6722759, sha256: "sha256:ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003"),
            ], license: "Apache-2.0"),
        "qwen3.5-4b": Entry(name: "Qwen 3.5 4B · 4-bit", backend: .mlx,
            baseURL: "https://huggingface.co/mlx-community/Qwen3.5-4B-MLX-4bit/resolve/32f3e8ecf65426fc3306969496342d504bfa13f3/",
            files: [
                File(name: "chat_template.jinja", bytes: 7756, sha256: "sha256:a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
                File(name: "config.json", bytes: 3366, sha256: "sha256:f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa"),
                File(name: "model.safetensors", bytes: 3034300695, sha256: "sha256:5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db"),
                File(name: "model.safetensors.index.json", bytes: 101944, sha256: "sha256:52e534c41f7b97708329c85f762e5882bf48bd5955a422c6ae74eba321e6048a"),
                File(name: "preprocessor_config.json", bytes: 390, sha256: "sha256:27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516"),
                File(name: "processor_config.json", bytes: 1300, sha256: "sha256:14932921ca485d458a04dafd8069fbb0a4505622a48208d19ed247115801385b"),
                File(name: "tokenizer_config.json", bytes: 1139, sha256: "sha256:e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
                File(name: "tokenizer.json", bytes: 19989343, sha256: "sha256:87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
                File(name: "video_preprocessor_config.json", bytes: 385, sha256: "sha256:7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13"),
                File(name: "vocab.json", bytes: 6722759, sha256: "sha256:ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003"),
            ], license: "Apache-2.0"),
        "gemma4-e4b": Entry(name: "Gemma 4 E4B · 4-bit", backend: .mlx,
            baseURL: "https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/",
            files: [
                File(name: "chat_template.jinja", bytes: 17336, sha256: "sha256:2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
                File(name: "config.json", bytes: 6628, sha256: "sha256:780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6"),
                File(name: "generation_config.json", bytes: 208, sha256: "sha256:d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
                File(name: "model.safetensors", bytes: 5146800534, sha256: "sha256:932b8271fc3fe65adcc78b96c10c6268bbfb13e8f67d1358727c0d6ee97e1eff"),
                File(name: "model.safetensors.index.json", bytes: 240961, sha256: "sha256:f8accac59ee7efe87e0c298c854610b262c3cadd477407503147c71209ff0093"),
                File(name: "processor_config.json", bytes: 1316, sha256: "sha256:de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
                File(name: "tokenizer_config.json", bytes: 2740, sha256: "sha256:080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
                File(name: "tokenizer.json", bytes: 32169626, sha256: "sha256:cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
            ], license: "Apache-2.0"),
        "gemma4-12b": Entry(name: "Gemma 4 12B · 4-bit", backend: .mlx,
            baseURL: "https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/",
            files: [
                File(name: "chat_template.jinja", bytes: 17466, sha256: "sha256:36e3a42e5cf14cd0020e72d92e1fdd9970f59b82170e421f0cbe1bb42bead3f0"),
                File(name: "config.json", bytes: 5415, sha256: "sha256:fbc1c1cb48ed86ec98482b2d41f5a03d3991aba74b7c29a93d430761e6518a38"),
                File(name: "generation_config.json", bytes: 260, sha256: "sha256:a8349d9bd64cc5841297fcb5002f0fdc4749c473c8f1b10ea337f9ce4ee7014e"),
                File(name: "model-00001-of-00002.safetensors", bytes: 5351756584, sha256: "sha256:0d58feed0c98a69c07317b4481aeae5ab2785f12a496ea96ab24c4842808de78"),
                File(name: "model-00002-of-00002.safetensors", bytes: 1389282927, sha256: "sha256:5b00a1bcb596ce6e827b4cdea6ecf2a0f35bb01306eb87c1ea4b3bcde36c7755"),
                File(name: "model.safetensors.index.json", bytes: 135329, sha256: "sha256:9ac99e7a6cf3e4d40eb8df01644fe9c04036ace94f3389df35db9d9449758516"),
                File(name: "processor_config.json", bytes: 868, sha256: "sha256:016a1db9c4f41ea0c61919c46855ea5e7c45c6e4ae4bfbedfb5b6bed79a2fe92"),
                File(name: "tokenizer.json", bytes: 32169626, sha256: "sha256:cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                File(name: "tokenizer_config.json", bytes: 2719, sha256: "sha256:fc1384a911d2c9860ac07bc3ceafff20bff26695991744b7dbe5e1e4522bfa57"),
            ], license: "Apache-2.0"),
        "gemma4-26b-a4b": Entry(name: "Gemma 4 26B-A4B · 4-bit", backend: .mlx,
            baseURL: "https://huggingface.co/mlx-community/gemma-4-26b-a4b-it-4bit/resolve/0d77464eeb233a2da68ebf9d7dc4edaac7db956d/",
            files: [
                File(name: "chat_template.jinja", bytes: 17466, sha256: "sha256:36e3a42e5cf14cd0020e72d92e1fdd9970f59b82170e421f0cbe1bb42bead3f0"),
                File(name: "config.json", bytes: 12180, sha256: "sha256:419e13a27ec359654c1ce7dd06d1a87149fd07d0c8af9f770494185e62e1b2ba"),
                File(name: "generation_config.json", bytes: 208, sha256: "sha256:d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
                File(name: "model-00001-of-00003.safetensors", bytes: 5320218487, sha256: "sha256:683f420ee09550b8027bf0335c4202e196b37eb520b60a4bcbe8690b9e388c07"),
                File(name: "model-00002-of-00003.safetensors", bytes: 5363328422, sha256: "sha256:feab2873c2976fb7ed666f8462549564a29409364388e0c8f6b015729d165e15"),
                File(name: "model-00003-of-00003.safetensors", bytes: 4657658867, sha256: "sha256:bc607486deb1de5bc7e459932fda5c776a4f816b368feaa661bab8cfbb47e567"),
                File(name: "model.safetensors.index.json", bytes: 176940, sha256: "sha256:bf198c9f5ea6462addca1966e5dd669c407537a876e82cf06db9084c5c850b13"),
                File(name: "processor_config.json", bytes: 1316, sha256: "sha256:de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
                File(name: "tokenizer.json", bytes: 32169626, sha256: "sha256:cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                File(name: "tokenizer_config.json", bytes: 2740, sha256: "sha256:080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
            ], license: "Apache-2.0"),
    ]
}
