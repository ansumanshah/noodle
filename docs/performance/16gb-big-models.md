# Big models on a 16 GB Mac

Mac mini M4, 16 GB, macOS 26. Each run goes through `noodle model serve` in a temporary `NOODLE_HOME` with the pinned weights cloned in, wrapped in `build-queue --solo mem-guard`. A run starts only when the pressure level is 1 and swap is at most 1 GB. The weights were read from an external SSD, so cold page-ins are slower than they would be from the internal disk.

Every request is a chat completion: a 4-token warm-up, then 400 and 200 tokens, then a 2,115-token prompt for prompt speed. Speeds are llama-server's own `timings`. Footprint is `footprint`'s peak for llama-server and leaves out the weights it reads through mmap, which macOS can drop under pressure.

## Qwen 4 35B-A3B, UD-IQ1_S, llama.cpp b13007

All runs below had other apps and build jobs open: 8.0-9.7 GiB available at start (installed memory minus app, wired and compressed memory), swap 0.9-1.0 GB. No run reached a quiet Mac (swap 0): swap stayed above 1 GB for three hours afterwards.

| Setup | Load s | Decode tok/s (400 / 200) | Prompt tok/s (2,115 tokens) | Peak footprint | Lowest available | Stable |
|---|---|---|---|---|---|---|
| 99 expert layers on the CPU (default) | 57.7 * | 12.9 / 12.0 | 125 | 1,183 MB | 7.55 GiB | yes |
| 10 on the CPU | 18.3 | 5.9 / 12.1 | 137 | 1,173 MB | 6.77 GiB | yes |
| 10 on the CPU, MTP | 8.2 | 10.1 / 10.9 | 103 | 1,955 MB | 6.97 GiB | yes |
| 99 on the CPU, `--moe-cache-mib 2048` | 15.7 | 10.5 / 8.3 | 79 | 3,237 MB | 5.46 GiB | yes |
| All on the GPU, MTP | 15.4 | 8.9 / 9.2 | 73 | 1,939 MB | 6.23 GiB | yes |

\* First run in the home: includes downloading the 17 MB llama.cpp runtime and a cold page cache.

MTP accepted 194 of 610 drafted tokens on the 400-token answer, too few to pay for the extra pass. The GPU expert cache cost 2 GB of footprint and lost speed.

At this much free memory nothing beats 99 layers on the CPU, so 16 GB keeps it. Launch now puts every expert on the GPU only when the model's GPU part plus 3 GiB fits in memory available at launch, stays under two thirds of RAM (the Metal working-set cap) and pressure is normal. The 11.5 GB n-gram shard stays on disk and is not counted, so Qwen 4 UD-IQ1_S (9.75 GB on the GPU) goes all-GPU on a quiet 16 GB Mac with 12.75 GB free.

### All on the GPU, quieter Mac (2026-12-06)

Same argv as Noodle's launch, `-c 16384`, Qwen's sampling (temperature 1.0, top_p 0.95, top_k 20, min_p 0), thinking off. The first run started at swap 0, the second at 76% free.

| Quant | GPU part | Load s | Decode tok/s | Prompt tok/s (2,672 tokens) | Result |
|---|---|---|---|---|---|
| UD-IQ1_S | 9.75 GB | 27 | 29.2-30.4 | 281 | stable, no swap growth; code answer right except one hand-written assert, recall question right |
| UD-IQ1_S, `-c 32768` | 9.75 GB | 28 | 29.7-32.6 | 279 (26,270 tokens) | stable, swap +44 MB; recall over the 26K prompt right |
| UD-IQ2_XXS | 11.88 GB | - | - | - | swap +1.7 GB during load, mem-guard stopped it |
| UD-IQ2_XXS, 99 expert layers on the CPU | 11.88 GB | 23 | 7.8-8.7 | 103 | stable; all three answers right (functional check for the 24 GB pin) |

IQ1_S all-GPU matches the 30-35 tok/s others report on a 16 GB M4. IQ2_XXS is past the Metal working set (two thirds of RAM, 10.67 GiB) with this Mac's usual apps open; reports of it at 32 tok/s are on a Mac with nothing else open. Launch's fit rule already keeps it off the GPU here, so 16 GB stays on IQ1_S. Launch gives Qwen 4 a 32K context here, enough for Claude Code's system prompt and tools.

Claude Code against `noodle model serve` (UD-IQ1_S, settings as the app's Set Up writes them, tools Bash, Edit and Read): given a small invoice module that charged VAT on the pre-discount amount, it fixed the cause, added a discounted-invoice test and ran the tests in 8 turns and 197 s. Raw result: `qwen4-iq1s-claude-code-2026-12-06.json`.

### An app opening mid-chat

Same default setup. Eight seconds into the 400-token answer, a process allocated 4 GiB of incompressible memory and held it, a harsher stand-in for a browser starting. The 400-token answer finished at 9.3 tok/s and the 200-token one at 6.1 tok/s, then pressure reached warning with swap 1.16 GB above the start, and mem-guard stopped the run. The model's own watchdog uses the same rule, so it would also have stopped the model here rather than let the Mac swap. Smaller or compressible allocations were not tried.

## Inkling 2 Mini

UD-IQ2_XXS (8.49 GB, one file) through llama.cpp b13007 on the 16 GB Mac mini M4, 8K context, all layers on the GPU (`--n-cpu-moe 0`), 2026-12-06. Loaded in 18 s. Swap stayed at 1.48 GB, no growth. Thinking is on by default and the answer comes after the reasoning.

| prompt tokens | prompt tok/s | generated tokens | decode tok/s | answer |
| ---: | ---: | ---: | ---: | --- |
| 16 | 35.5 | 4 | 15.5 | cut by the 4-token cap, inside the reasoning |
| 40 | 63.6 | 862 | 10.7 | correct duration parser with three passing asserts |
| 2,549 | 65.8 | 159 | 9.3 | "61", correct needle in a 2.5K-token list |

An earlier run with the experts on the CPU (`--n-cpu-moe 99`) loaded in 18 s and decoded 2.4 tok/s while VM tests ran. The catalog pins UD-IQ2_XXS for 16 GB and up. Raw JSON: `benchmark-results/models-2026-11-and-12/16gb/inkling-gpu2.json`.

Earlier notes: the pinned GGUFs (`unsloth/Inkling-2-Mini-GGUF` at `8078d149286eec7193795413b9e0643da6d11fa1`: UD-IQ2_XXS, UD-Q2_K_XL, the dspark drafter and mmproj-F16) and the MLX 2.5-bit pack are verified on the external disk, but the swap gate never opened again. The model is a 128-expert, 8-active MoE with 24 layers (GGUF architecture `inkling2_loop`, which b13007 loads), so `LlamaServer.handles` routes it to llama.cpp.

## Gemma 4 E4B with its drafter

The default model (`mlx-community/gemma-4-e4b-it-4bit`) with Google's drafter (`google/gemma-4-E4B-it-assistant` at `8d0031ea`), mlx-serve 26.12.2, 32K context, 8-bit KV cache, 16 GB Mac mini M4, 2026-12-17. Four answers of up to 400 tokens per cell, two server starts each way, order swapped. Decode tok/s, median:

| task | temperature | plain | drafter | ratio |
| --- | ---: | ---: | ---: | ---: |
| explain | 0 | 34.1 | 32.7 | 0.96 |
| explain | 1.0 | 33.9 | 31.3 | 0.92 |
| code | 0 | 34.0 | 30.9 | 0.91 |
| code | 1.0 | 33.5 | 32.4 | 0.97 |
| rewrite an email | 0 | 33.7 | 33.9 | 1.00 |
| rewrite an email | 1.0 | 32.8 | 31.9 | 0.97 |

Not shipped: no task got faster, and it needs about 160 MB more memory. mlx-serve often gave up on the drafter mid-answer because too few guesses were accepted. By default it does not start it at all on ordinary text (its n-gram gate), so these runs send `enable_drafter: true`. Raw JSON: `benchmark-results/models-2026-11-and-12/16gb/gemma4-e4b-drafter.json`.

## Muse Glimmer 1.5 30B (2026-12-19)

Dense 30B, GGUF architecture `muse-glimmer`, llama.cpp b13494, this 16 GB Mac while other sessions ran an Android
emulator and builds (5 to 9.5 GB of swap already in use before each run). Each run was under `mem-guard`, which stops
a run that adds more than 1,024 MB of swap.

| File | Size | Result |
|---|---|---|
| unsloth UD-IQ2_XXS | 10.74 GB | Stopped during load twice: swap +1,061 MB, then +2,759 MB with a 2,048 MB limit |
| bartowski IQ2_XXS | 8.92 GB | Loads in 18 to 28 s, 7.6 to 8.1 tokens/s, prompt 48 to 58 tokens/s. Shipped |
| AtomicChat IQ2_XXS | 7.96 GB | Loads in 20 to 24 s, 8.4 tokens/s, but one reply failed to parse and the needle question got no answer in 300 tokens |

The shipped file through `noodle model serve` (8K context, q8 cache, all layers on the GPU): a correct
`parse_duration` with three asserts after 1,225 tokens (about 155 s), and a correct `get_weather` tool call after 874
tokens (about 110 s). It found the needle in a 2,111-token list and answered `391, Canberra`. It reasons before every
answer even with thinking off in the request, so with thinking on and a 2,000-token limit the same two prompts ran out
of tokens before answering. Text only: the image and video projector is not loaded.
Raw output: `benchmark-results/models-2026-11-and-12/glimmer-1.5/`.

## nanoattention 0.3.7

Cannot run either model on 16 GB. It accepts only 4- and 8-bit MLX weights (`src/weights.zig` infers bits per tensor and rejects others; `config.zig` `supportedBits` is 4 or 8). It maps each whole safetensors file into one Metal buffer (`src/metal.m`, `fm_wrap`) rather than streaming experts, and the smallest 4-bit checkpoints are about 17 GB (Inkling) and 19 GB (Qwen 4).

Raw JSON per run: `benchmark-results/models-2026-11-and-12/16gb/`.

## Local coding smoke test (2026-12-30)

Mac mini M4, 16 GiB, macOS 27.3.1, llama.cpp b13494, [coding runner](../../bench/models-README.md#small-coding-jobs-on-a-16-gb-mac). One slot, 4K context, temperature zero, 128 generated tokens per attempt, up to one retry after a failing case. LFM3 1.7B Q4_K_M weighs 1,099,627,808 bytes. Each row is one run in the order shown. Decode is the median server rate for replies of at least eight tokens. Request time includes retries and excludes load. Peak footprint excludes reclaimable mapped weights.

| Model | KV | Output | First pass | After feedback | Requests, s | Median tok/s | Peak footprint | Added swap |
|---|---|---|---:|---:|---:|---:|---:|---:|
| LFM3 1.7B | q8_0 | Free | 1/6 | 1/6 | 15.30 | 66.41 | 246 MB | 0 MiB |
| LFM3 1.7B | f16 | Free | 1/6 | 1/6 | 15.46 | 65.49 | 292 MB | 0 MiB |

Both unconstrained runs solved only the interval intersection. Extra function definitions and truncated reasoning failed the single-expression contract. The q8_0 run used 46 MB less peak process memory with the same score. Speed differences this small are inconclusive. The Mac already had about 2.9 GiB in swap. Qwen 4 failed admission before launch, so there is no fresh Qwen speed or coding score.

To repeat these rows, run `python3 -B bench/coding.py lfm --unconstrained` then add `--cache f16`. The initial Nanbeige 4.3 3B load needed 4,713 MiB available and found 4,419 MiB. Later, memory pressure blocked the constrained-output comparison, free-form ask example and Nanbeige retry. No scores are assigned to skipped runs. The separate existing-engine client was checked against a synthetic loopback server.

## Unit-tested repairs on a busy Mac mini (2026-12-31)

Mac mini M4, 16 GiB, macOS 27.3.1. The [2,048-token test](../../bench/models-README.md#unit-tested-bug-fixes) uses six Python functions and six checks per function. These attempts used exclusive build slots. Other apps remained open. No session completed all six functions.

| Pack | Configuration | Observation |
|---|---|---|
| Gemma 4 E4B 4-bit | mlx-serve 26.12.6, MLX | Deferred before launch. The runner measured 3,276 MiB available against a 6,988 MiB requirement. |
| Gemma 4 E4B Q4_K_M | llama.cpp b13494, CPU mmap | Memory pressure reached level 2. The monitor stopped the server with 0 MiB of swap growth. |
| Inkling 2 Mini UD-IQ2_XXS | llama.cpp b13494, CPU mmap | The eight-token warm-up decoded at 2.20 tok/s. Memory pressure reached level 2 during the first repair. The monitor stopped the server with 0 MiB of swap growth. |
| Qwen 4 35B-A3B UD-IQ1_S | llama.cpp b13494, CPU mmap | Deferred before launch at pressure level 2 with 3,635 MiB available. |

The first two CPU trials reserved 3 GiB at launch. After both pressure stops, the CPU profile requires 5 GiB available at launch and checks the 2 GiB reserve while running. A warm-up cannot establish task throughput. These observations describe one machine under load and carry no weight in For You.
