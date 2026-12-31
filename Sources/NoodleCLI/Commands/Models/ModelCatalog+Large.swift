import NoodleModels

extension ModelCatalog {
    static let largeEntries: [String: Entry] = [
        "hf.co/bartowski/Tiiny_OpenFrogNano-4B-GGUF:Q4_K_M": Entry(name: "OpenFrogNano 4B · Q4_K_M", backend: .llamaCPP,
            baseURL: "https://huggingface.co/bartowski/Tiiny_OpenFrogNano-4B-GGUF/resolve/fda227e0ccd4001a834356b3fa1503e922532ed0/",
            files: [
                File(name: "Tiiny_OpenFrogNano-4B-Q4_K_M.gguf", bytes: 2_736_583_328,
                     sha256: "sha256:f7768dcff3b1ae2db82f111a6d3495a63f0b06811c902ddd1e3f2d3f52717745"),
            ], license: "Apache-2.0"),
        "hf.co/niruai/NVIDIA-Nemotron-Labs-Dory2.0-4B-GGUF:Q4_K_M": Entry(name: "Dory 2.0 4B · Q4_K_M", backend: .llamaCPP,
            baseURL: "https://huggingface.co/niruai/NVIDIA-Nemotron-Labs-Dory2.0-4B-GGUF/resolve/6f16393cbbf5ad26a29b52dbc61e57852aaeac87/",
            files: [
                File(name: "Dory2.0-4B-Q4_K_M.gguf", bytes: 2_693_927_648,
                     sha256: "sha256:33983d7eaee7fb9617af05f98b6cad81e636153d6cb4bd12c90c115f014ddd99"),
            ], license: "OpenMDW-1.1"),
        // Needs 24 GB or more; 16 GB Macs see it as too big. Community license: free under $10M yearly revenue.
        "ltx-2.5-video": Entry(name: "LTX 2.5 · video with sound", backend: .mlx,
            baseURL: "https://huggingface.co/ddalcu/LTX-2.5-MLX-Serve-4bit/resolve/e8f8c97cd6e4ff9c997e0d382c027ad9b61776bb/",
            files: [
                File(name: "LICENSE.md", bytes: 30938, sha256: "sha256:4e7dd26d9c9294e1e0549587505dcf4ba40c7c82c50850559f846f92245f6120"),
                File(name: "audio_vae.safetensors", bytes: 106509020, sha256: "sha256:d5cde5980a1e27c49188c6b1a17056ec5c06d333e5ecb66ef3e09d6e9e8cc011"),
                File(name: "config.json", bytes: 1039, sha256: "sha256:8a2b961cd343473ad73915dbca041a1257aca86807e36c4922dec97337333568"),
                File(name: "connector.safetensors", bytes: 6344495770, sha256: "sha256:028792ba757f509fef60b364a72976a86990930f29757f616a29149150476243"),
                File(name: "embedded_config.json", bytes: 2529, sha256: "sha256:a59ff335d763109068ace8475d41038ef6d4d7841307dd25e9bb1dbe0d5b0757"),
                File(name: "gemma4-12b-ltx-v1/chat_template.jinja", bytes: 18683, sha256: "sha256:ae53464bf3be25802b3a5b37def7fd89667067d7577049b3b2d74c4d8de4c6d4"),
                File(name: "gemma4-12b-ltx-v1/config.json", bytes: 4438, sha256: "sha256:3e1cdcf5ee33ef59245b769e6077e7f68a88ff5ea47e3910310303fa36c4918a"),
                File(name: "gemma4-12b-ltx-v1/generation_config.json", bytes: 255, sha256: "sha256:c70f87dc2995fc43406c0bcfb41b69c6d31c2d0c033fa09e536ffabc091ae24c"),
                File(name: "gemma4-12b-ltx-v1/model.safetensors", bytes: 6699162168, sha256: "sha256:be2d3f3d7f13b61a6ab391981b2c8c98f99135edfbde6adcae32d81f155744dd"),
                File(name: "gemma4-12b-ltx-v1/processor_config.json", bytes: 1382, sha256: "sha256:6b938e76555b3e9946890770e1abcd442a4718f34041a58e8139dc8ad34545c9"),
                File(name: "gemma4-12b-ltx-v1/tokenizer.json", bytes: 32169626, sha256: "sha256:cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                File(name: "gemma4-12b-ltx-v1/tokenizer_config.json", bytes: 3736, sha256: "sha256:794a39f8330ce05020774c70c091225bc5f031b9cacf41fc20e52eb54b4b52d8"),
                File(name: "quantize_config.json", bytes: 100, sha256: "sha256:473aec38f34570fe7379d337e00fa191240cd9578da17df1f55df247b735012f"),
                File(name: "spatial_upscaler_x2_v1_1.safetensors", bytes: 995745061, sha256: "sha256:755f69dcb8a3f9589045925eb4a2237e9969f9c026a016393bc395e65ebd5788"),
                File(name: "spatial_upscaler_x2_v1_1_config.json", bytes: 275, sha256: "sha256:c0646d97bf1bc3fa6e66ec7d17f16ef31b717e64bf86474b7dc3993b6c42346a"),
                File(name: "split_model.json", bytes: 412, sha256: "sha256:9bf609bb903f121487469216b48cf413f6d6c0eb9256e8883f8d78d1d7ffd178"),
                File(name: "temporal_upscaler_x2_v1_0.safetensors", bytes: 261945581, sha256: "sha256:982bc28b455ed22de1e39a9fcf5213299de4e15f948ae3bd2cee65550e019628"),
                File(name: "temporal_upscaler_x2_v1_0_config.json", bytes: 273, sha256: "sha256:f890af9e95cde921d6e2eb6c334742a81c53c25c3fdc817b4b363622e2c08f3f"),
                File(name: "transformer-dev.safetensors", bytes: 11320068903, sha256: "sha256:bc27304a10eec28c78b2d56854aed0c24e2594c8fd99a706334951aa6b83bd0a"),
                File(name: "transformer-distilled.safetensors", bytes: 11320068903, sha256: "sha256:de348de0c038e7d430fbae6ebccf2badcfd861088a64ab20f3851cdbde2af635"),
                File(name: "vae_decoder.safetensors", bytes: 814349515, sha256: "sha256:edcc3294126fc3ec9f11e83088cc39026b8efdce0fd17987f2c90661da2e0ddb"),
                File(name: "vae_encoder.safetensors", bytes: 637885335, sha256: "sha256:101970a6cdc83345fa591027d0e5106ae53a1b291220f76640b58c2177e407a5"),
                File(name: "vocoder.safetensors", bytes: 258314115, sha256: "sha256:7316de9d2700a91497a833cb572ded629b0d2709b964917525acc22c7439a3f8"),
            ], kind: .videoGeneration, license: "LicenseRef-LTX-2-Community"),
        // Hears and speaks on llama.cpp's /v1/realtime: the second file is the part that does. English only.
        "hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M": Entry(name: "LFM3 Audio 2B · voice", backend: .llamaCPP,
            baseURL: "https://huggingface.co/LiquidAI/LFM3-Audio-2B-GGUF/resolve/16545e15b5d3a32fb419bc7a35a5874eff7ff830/",
            files: [
                File(name: "LFM3-Audio-2B-Q4_K_M.gguf", bytes: 1_099_626_016,
                     sha256: "sha256:9a773289bd321ed879cd3a76545f6aca506e403851a45fb315420aee45625be2"),
                File(name: "mmproj-LFM3-Audio-2B-Q8_0.gguf", bytes: 303_811_840,
                     sha256: "sha256:2b6648b1fd48af16aa0877b0592b144d15070783673e038a379fdbc51d40e365"),
            ], license: ModelLicense.lfm),
        // Runs on llama.cpp (ADR 0025): mlx-serve rejects qwen4exp. Shard 2 is the n-gram table that stays on disk,
        // so only shard 1 counts as resident. IQ2_XXS exceeds the Metal working set at 16 GB.
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S": Entry(name: "Qwen 4 35B · 1-bit", backend: .llamaCPP,
            baseURL: "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/",
            files: [
                File(name: "UD-IQ1_S/Qwen4-35B-A3B-UD-IQ1_S-00001-of-00002.gguf", bytes: 9_752_076_384,
                     sha256: "sha256:83f6df72874c45d9340bb44a4de493a20484422035cb1c9b25cbf36d807a9a96"),
                File(name: "UD-IQ1_S/Qwen4-35B-A3B-UD-IQ1_S-00002-of-00002.gguf", bytes: 11_520_258_240,
                     sha256: "sha256:419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4"),
            ], license: "Apache-2.0", minimumMemory: 16 << 30, residentBytes: 9_752_076_384),
        // The 16 GB path to Inkling 2 Mini: the MLX packs need 12.4 GB free. All on the GPU at 8.5 GB, about 10 tok/s,
        // no swap growth (16gb-big-models.md).
        "hf.co/unsloth/Inkling-2-Mini-GGUF:UD-IQ2_XXS": Entry(name: "Inkling 2 Mini · 2-bit GGUF", backend: .llamaCPP,
            baseURL: "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/8078d149286eec7193795413b9e0643da6d11fa1/",
            files: [
                File(name: "Inkling-2-Mini-UD-IQ2_XXS.gguf", bytes: 8_486_237_632,
                     sha256: "sha256:2f953a44281cf861b19ccfdb2ce65f7648e1e92bda4af3729893604fd907c544"),
            ], license: "Apache-2.0", minimumMemory: 16 << 30, residentBytes: 8_486_237_632),
        // Text only: the image and video projector is not loaded. 8.9 GB: the 10.7 GB file did not load on a 16 GB Mac.
        "hf.co/bartowski/Muse-Glimmer-1.5-30B-GGUF:IQ2_XXS": Entry(name: "Muse Glimmer 1.5 30B · 2-bit", backend: .llamaCPP,
            baseURL: "https://huggingface.co/bartowski/Muse-Glimmer-1.5-30B-GGUF/resolve/3c3ccdaf7ac7a143554f67852ad2979e7ceb3733/",
            files: [
                File(name: "Muse-Glimmer-1.5-30B-IQ2_XXS.gguf", bytes: 8_920_843_136,
                     sha256: "sha256:44ec116c9c5dae4c24b04ed98f5c626274e49cd81a9d775b5642b6b6f58e2e8a"),
            ], license: "Apache-2.0", minimumMemory: 16 << 30, residentBytes: 8_920_843_136),
        // 24 GB and up: the GPU part (11.9 GB) is past the 16 GB Metal working set, where it swapped (16gb-big-models.md).
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS": Entry(name: "Qwen 4 35B · 2-bit", backend: .llamaCPP,
            baseURL: "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/",
            files: [
                File(name: "UD-IQ2_XXS/Qwen4-35B-A3B-UD-IQ2_XXS-00001-of-00002.gguf", bytes: 11_876_524_128,
                     sha256: "sha256:514843cfeff9b3d621db01b91ede4607b8796b2a3ad84a22120914bbc1cfa295"),
                File(name: "UD-IQ2_XXS/Qwen4-35B-A3B-UD-IQ2_XXS-00002-of-00002.gguf", bytes: 11_520_258_240,
                     sha256: "sha256:419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4"),
            ], license: "Apache-2.0", minimumMemory: 24 << 30, residentBytes: 11_876_524_128),
        // 48 GB and up, unverified here: measured by others on a 48 GB M4 Pro at 45 tok/s with 128K context.
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M": Entry(name: "Qwen 4 35B · 4-bit", backend: .llamaCPP,
            baseURL: "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/",
            files: [
                File(name: "UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf", bytes: 23_664_328_800,
                     sha256: "sha256:e726deb276e49404c7f4c9f9b095755f658504fc7a2debd81c23f50be45f7d76"),
                File(name: "UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf", bytes: 11_520_258_240,
                     sha256: "sha256:419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4"),
            ], license: "Apache-2.0", minimumMemory: 48 << 30, residentBytes: 23_664_328_800),
    ]
}
