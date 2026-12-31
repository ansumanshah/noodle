# Local model benchmark

`model_bench.py` measures an already-running OpenAI-compatible server on loopback HTTP. It uses only Python's standard library. It does not start an engine, install a runtime, or download a model.

Run one engine at a time on the same Mac, on AC power, with other heavy work stopped. Keep the same context limit, sampling settings, harness version, and workload counts. Use a 4,096-token server context. The harness defaults to 128 generated tokens at most, five warmups per prompt class, and 30 measured requests per class. Configure the context limit when starting each server; the harness does not change it.

```sh
python3 bench/model_bench.py \
  --base-url http://127.0.0.1:11550/v1 \
  --model qwen3-bench --label noodle-gguf \
  --key-file build/model-bench/noodle-home/models/key \
  --metadata build/model-bench/noodle-gguf-metadata.json \
  --output build/model-bench/noodle-gguf.json

# Stop Noodle's model server before starting the selected Ollama model server.
python3 bench/model_bench.py \
  --base-url http://127.0.0.1:11434/v1 \
  --model qwen3-bench --label ollama-gguf \
  --metadata build/model-bench/ollama-gguf-metadata.json \
  --output build/model-bench/ollama-gguf.json
```

Use a private, current-user-owned regular file with mode `600` or `400` for `--key-file`. The key is read from that file and sent in the Authorization header. It is excluded from the report and never passed as a command-line argument. Proxy environment variables are ignored, and redirects are refused. The base URL must be HTTP on a loopback IP address or `localhost` resolving only to loopback addresses.

To repeat the comparison, import the same GGUF (the Modelfile below names it) into both products as `qwen3-bench`; do not substitute an Ollama library tag. Check the imported copy/blob digest too. Noodle uses an isolated `NOODLE_HOME` and `model serve qwen3-bench --port 11550`.

Ollama 0.40.16's `/v1/completions` applies a chat template unless configured otherwise. The benchmark import uses this Modelfile, with the actual absolute file path:

```text
FROM /absolute/path/Qwen3-0.6B-Q4_K_M.gguf
TEMPLATE """{{ .Prompt }}"""
PARAMETER num_ctx 4096
PARAMETER repeat_penalty 1.0
```

Start only the benchmark's server with `OLLAMA_GO_TEMPLATE=1`, `OLLAMA_NUM_PARALLEL=1`, `OLLAMA_MAX_LOADED_MODELS=1`, `OLLAMA_CONTEXT_LENGTH=4096`, `OLLAMA_FLASH_ATTENTION=1`, `OLLAMA_KV_CACHE_TYPE=f16`, `OLLAMA_NO_CLOUD=1`, `OLLAMA_KEEP_ALIVE=-1`, and `LLAMA_ARG_CACHE_RAM=128`. Set `OLLAMA_HOST` to its dedicated loopback port and `OLLAMA_MODELS` to the benchmark directory. Use the same host for `ollama create`. These are the tested pinned-version settings; the `LLAMA_ARG_CACHE_RAM` variable is inherited by its bundled llama.cpp runner. Noodle passes its 128 MiB limit explicitly.

Verify the native `/api/generate` diagnostic with `"_debug_render_only": true` before timing. Its `_debug_info.rendered_template` must exactly match the harness prompt. The OpenAI diagnostic response omits that field. Then compare actual per-request `usage.prompt_tokens` as a second check. The recorded pair also has identical completion token counts and output. A model name alone does not prove matching work.

The normal Ollama command-line server creates `~/.ollama/id_ed25519` and its public key on first startup even with a separate model directory. Preserve existing files. The recorded orchestration removed only its own newly created, unchanged keys after stopping its owned process group; it did not change `HOME`, shell configuration or installed apps.

The metadata JSON should record the Mac model, chip, RAM, macOS version, power mode, engine and runtime versions, exact model revision or digest, weight format, quantization, context limit, cache settings, and server launch settings. Record the run order and any background load. Leave LM Studio out of a comparison when it is absent; do not infer its performance from another engine.

## Prompts and requests

The short prompt asks for a paragraph about workshop organization. The long prompt includes 32 synthetic workshop records and asks for a summary. Its target is roughly 1,000 input tokens; each server's reported `usage.prompt_tokens` gives the actual count. Both fit the intended 4,096-token context with the default output limit.

Every warmup and measured prompt starts with a unique identifier immediately after the fixed user-role marker. Identifiers derive from the seed, prompt class, phase, and sample index. Engines receive identical prompt strings when those settings match. This limits reusable prompt prefixes, although the role marker and part of the identifier label remain shared. It does not disable server caching.

Requests use `/v1/completions` with the raw [Qwen3 tokenizer template](https://huggingface.co/Qwen/Qwen3-0.6B/blob/main/tokenizer_config.json), no system message, and this exact nonthinking assistant prefill:

```text
<|im_start|>user
{content}<|im_end|>
<|im_start|>assistant
<think>

</think>

```

The Python constant and every raw request body are saved in the report, including the exact trailing newlines. Completions avoid differences between backend chat-template rendering. The request uses `temperature: 0`, `top_p: 1`, `seed: 7`, streaming with usage, and stops at `<|im_end|>` or `<|endoftext|>`. A seed is a requested setting, not a guarantee of equal generated text across runtimes.

The run sends all short warmups, then short measurements, followed by long warmups and measurements. Requests are sequential with a new HTTP connection for each. Model load time is outside the intended measurement; confirm each model is loaded before running the harness. Warmups remain in the raw evidence but are excluded from summaries.

## Measurements and evidence

- **TTFT:** client request start to the first nonempty completion text delta. Whitespace counts as text; empty chunks do not.
- **Total latency:** client request start through the completed SSE stream and usage validation. It includes HTTP setup and client parsing.
- **Client decode tokens/s:** `(completion_tokens - 1) / (last_text_time - first_text_time)`. A single text chunk or fewer than two output tokens yields `null`. This is a client streaming proxy. Chunks can contain multiple tokens, and server token counts can include tokens that do not appear as text.
- **Token counts:** the server's prompt and completion usage, retained for every sample. Output lengths can differ despite matching sampling settings.
- **p50 and p95:** sorted samples with linear interpolation at `(n - 1) × percentile`. Only successful measured samples enter these summaries. Each metric reports its sample count.

Each JSON file retains prompts, request settings, raw SSE, event arrival times, generated text, usage, finish reason, and per-sample errors. It also includes a prompt-set SHA-256 for checking that both runs used the same workload. The report is atomically checkpointed before and after each sample. HTTP errors, SSE errors, malformed events, missing usage, and a stream ending without `[DONE]` stop the run with a nonzero exit and a partial report. A single request has a 180-second socket timeout; a response is limited to 8 MiB.

Inspect generated text and finish reasons before publishing. `finish_reason: length` means the output reached the requested cap. A complete benchmark report does not establish answer quality. Publish raw JSON with any chart and retain failures. For website evidence, repeat runs in alternating engine order and report the machine, model formats, sample counts, and limitations alongside the numbers.

MLX 4-bit and GGUF `Q4_K_M` use different weight representations and quantization schemes. Matching the source model and parameter count does not make their weights numerically equal. Describe this as a comparison of these local serving configurations. Do not claim equal-weight inference, backend-only speed differences, or a general winner from these runs.

## Small coding jobs on a 16 GB Mac

Use Python 3.11+ and a local GGUF with the llama-server binary Noodle already installed.
The runner uses one temporary loopback server, one slot, a 4,096-token context,
8-bit K and V, and a 64 MiB prompt cache. It asks the template to disable thinking.
Some templates ignore this request. It never downloads a model, changes settings
or contacts your existing Noodle server.

```sh
echo 'Fix this Python bug and give one edge case: def pages(n, size): return n // size' | python3 bench/coding.py lfm --ask
python3 bench/coding.py lfm
python3 bench/coding.py nanbeige
python3 bench/coding.py lfm --cache f16
python3 bench/coding.py lfm --unconstrained
python3 bench/coding.py served-model-name --port 8000
```

The aliases select installed Q4_K_M packs of LiquidAI LFM3 1.7B and Nanbeige 4.3 3B.
You can also pass a trusted local GGUF path. For another build, use
`--server /absolute/path/to/llama-server`. Use `--context 8192` for a larger excerpt.
Include the failing test, the relevant function and its constraints in the prompt.
Leave space for the response. Ask mode prints text to stdout and metrics to stderr.
Review the suggestion before using it. Ask mode does not grade or apply it.

Without `--ask`, the runner asks for six small Python repairs. Each must be one
integer or boolean expression. By default a llama.cpp grammar requests one
`return` line. Use `--unconstrained` to measure the same prompts without that
format restriction. A bounded interpreter checks each answer against examples
withheld from the prompt. On failure the model gets one retry with the first
counterexample or a format error. The runner prints JSON including both attempts,
the number correct on the first attempt and after feedback, total time spent on
requests, and median server decode speed for replies at least eight tokens long.
The score includes format failures. This smoke check covers short fixes only.

For another engine, use `--port` with the exact served model ID. This sends only
the six public tasks and retries to an existing OpenAI-compatible chat endpoint
on 127.0.0.1. Choose a trusted local-only model. Use `--key-file` if required
with a private key file as described above. No process is started or stopped.
The engine controls memory, cache and context. Compare against `--unconstrained`
with matching settings. Missing token timings appear as null.

For servers the runner launches, pressure and swap are system-wide.
The runner requires normal pressure and an
estimated 2 GiB beyond the first weight file. At 6 GiB and above it also requires
at most 1 GiB in swap. It stops its child on a pressure warning or more than
192 MiB of swap growth. A split GGUF can occupy more than its first file.
The process peak from macOS footprint excludes reclaimable mapped weights.
Compare the same tasks and pack on an otherwise quiet machine. Run fixture tests
with `python3 -B bench/test_coding.py`.

## Mac mini measurements

`bench/daily.py` connects a local Noodle installation to a localmodel.run checkout.
Use Python 3.11+ on a base M4 Mac mini with 16 GiB. Set `SITE` to the site checkout.

```sh
python3 -B bench/daily.py list "$SITE"
python3 -B bench/daily.py discover "$SITE"
python3 -B bench/daily.py run "$SITE" --limit 3
python3 -B bench/daily.py idle "$SITE"
python3 -B bench/daily.py export "$SITE"
```

List shows eligible installed pairs and the last measurement date. Discover lists
catalog candidates by release with the catalog's approximate Q4 size in GiB.
Check the vendor, license, exact file and engine support before using
`noodle model pull`. Discovery itself makes no downloads. Run uses the latest
installed stable version of llama-server and mlx-serve for a single GGUF file
of up to 8 GiB. The model's source must match one catalog ID. It checks the
receipt SHA-256, starts each engine in a temporary home, and tests unseen
combinations first, then the least recently measured. To select a pair, add
`--model lfm3-1.7b --engine llama.cpp`. A successful pair runs at most once per day.

Run on a quiet machine. Each session uses one request at a time, 4,096 tokens
and unconstrained output. llama.cpp uses q8_0 and reports predicted tokens per
second. The mlx-serve GGUF backend uses its default f16 cache. One short warm-up
loads it on demand. For this backend, divide completion tokens after the first
by the increase in the server's decode histogram for exactly one request.
These are serving configurations. Differences can reflect the cache, model
template, warm-up or timing method. Keep raw numbers alongside the scores.

Raw reports stay under `$NOODLE_HOME/benchmarks/m4` (default `~/.noodle`).
Export replays the six repairs, verifies summaries, and writes only approved
fields into `src/data/noodle-m4.json` in the site checkout. It catches up missed
days and fails on conflicts. Failed runs never become zeroes. Review the diff,
run site tests, validation, build and link checks before publishing. Verify
the [public feed](https://localmodel.run/api/benchmarks/mac-mini-m4-16gb.json)
and [rendered measurements](https://localmodel.run/best-llm-for/apple-m4-16gb#benchmarks)
after the deployment. The exporter does not commit or push. Run the daily
fixture suite with `python3 -B bench/test_daily.py`.

Use `idle` for one scheduled check. It exits unless the Mac has had 15 minutes
without input, memory pressure is normal and CPU use is low. It tries one
installed configuration, skipping weight revisions and engine builds already
measured. Input during generation stops its own server and discards that run.
Failed configurations wait seven days before another attempt. The command
only saves local results. Scheduling and publication are separate steps.

## Short coding tasks on the M4 Mac mini

Mac mini M4, 16 GiB, macOS 27.3.1. The first pass found 19 distinct chat packs, counting both shards of a split GGUF together. Of 32 possible pairings, 5 GGUF architectures or variants are unsupported by the pinned mlx-serve. Six pairings completed on this busy machine. The scores below cover short expressions. Coding recommendations require the separate unit-tested suite described below.

| Weights | Engine | First try | With feedback | Median tok/s | Requests, s | Peak process footprint |
|---|---|---:|---:|---:|---:|---:|
| Qwen 3.5 4B MLX 4-bit | mlx-serve | 1/6 | 2/6 | 33.37 | 11.426 | 3099 MB |
| LFM3 1.7B Q4_K_M | llama.cpp | 1/6 | 1/6 | 63.46 | 15.442 | 248 MB |
| LFM3 1.7B Q4_K_M | mlx-serve | 0/6 | 0/6 | 61.48 | 18.323 | 571 MB |
| LFM3 Audio 2B Q4_K_M, text only | llama.cpp | 0/6 | 0/6 | 71.75 | 9.951 | 615 MB |
| LFM3 Audio 2B Q4_K_M, text only | mlx-serve | 0/6 | 0/6 | 63.94 | 24.086 | 567 MB |
| Qwen 3 0.6B MLX | mlx-serve | 0/6 | 0/6 | 418.07 | 3.214 | 924 MB |

The benchmark uses the Python expression repairs from `bench/coding_tasks.py`. It asks for pagination, overlap, discounted tax, rotation, retry policy and signed rounding. Each answer has a 128-token limit and one retry with feedback. A bounded evaluator checks hidden examples. Format failures and truncated answers count as failures. Qwen 3.5 4B solved overlap immediately and rotation on retry. Twelve helper checks used for Everyday are a separate workload.

One model at a time, one warm-up, 4096 context, temperature zero, seed 7, thinking requested off, no grammar. llama.cpp b13494 used q8_0 KV. mlx-serve 26.12.6 used native MLX defaults or GGUF f16. The audio projector loaded only on llama.cpp. Rates use attempts of eight or more tokens, from llama.cpp predicted speed or mlx-serve completion tokens after the first divided by the change in its decode histogram. Request time includes all attempts and excludes startup. The server metrics and tokenizers differ. Small samples can inflate rates. Each completed run reported zero swap growth. The macOS process peak excludes reclaimable mapped weights, so it cannot establish total memory required.

### Incomplete coverage

| Weights still missing a clean result | Engine coverage |
|---|---|
| Nanbeige 4.3 3B, Spark X2.6 4B, Gemma 4 E2B and E4B, Qwen 3.5 9B, Ternary Bonsai 2.5 27B GGUF | Both engines |
| Qwen 4 35B A3B IQ1_S and IQ2_XXS, Inkling 2 Mini IQ2_XXS and Q2_K_XL, Muse Glimmer 1.5 30B GGUF | llama.cpp only |
| Gemma 4 E4B, Inkling 2 Mini 2-bit and oQ2.5e, Ternary Bonsai 2 27B MLX | mlx-serve only |

Some loads were deferred before starting. Others hit memory pressure, including one Nanbeige mlx-serve load where system swap grew 717 MiB before the monitor stopped the process. No partial run counts as zero. The monitor checks pressure and swap every half second, so the system can overshoot the 192 MiB stop threshold. Retry with normal pressure and at least 2 GiB of headroom beyond the weights, with another 2 GiB reserved for GGUF on mlx-serve. Large loads also require at most 1 GiB of existing swap.

For You reads completed records from the local worker and private summaries in `benchmarks/vault` inside the Noodle home. Results must match hardware, engine version, model ID, format and pack size. Compare can show results below the recommendation threshold. A benchmark names the tested engine. Auto Optimize uses Noodle's regular launch policy.

## Unit-tested bug fixes

For You uses `python-bugfix-v1` for Coding. Compare keeps the earlier 128-token expression repairs separate. Neither those scores, helper checks nor public leaderboards can qualify a coding recommendation.

Each model receives the full failing Python function, its contract and one failing test. Five more checks per function are withheld from the initial prompt. The six fixtures cover tax after a discount, HTTP download resumption, capped usage after refunds, missing samples during an outage, Noodle's streamed-weight memory estimate and rolling window boundaries. These are small reproducible functions. They do not measure multi-file work, editing tools or repository navigation.

The grader parses a restricted Python subset and evaluates it with bounded integer operations, input-only loops and a step limit. It never executes a generated program or loads an import from the answer. All six checks must pass for a fix to count. Truncation, invalid format and unsupported syntax fail the attempt. Each failure gets one retry with feedback. Thinking is requested, with 2,048 generated tokens per attempt including reasoning, a 4,096-token context, temperature zero, seed 7 and one slot. The result includes the median server decode rate over attempts and the maximum process footprint across clean sessions. Mapped weights may be reclaimable.

Use Python 3.11+ on a base M4 Mac mini with 16 GB. Supply the folder containing the exact original filenames from the Noodle catalog. The Qwen folder must contain both shards. The MLX folder must contain exactly the pinned files. The runner checks SHA-256 before inference and never downloads or deletes weights.

| Alias | Pack | Engine |
|---|---|---|
| `frog` | [OpenFrogNano 4B Q4_K_M](https://huggingface.co/bartowski/Tiiny_OpenFrogNano-4B-GGUF) | llama.cpp b13494 |
| `dory` | [Dory 2.0 4B Q4_K_M](https://huggingface.co/niruai/NVIDIA-Nemotron-Labs-Dory2.0-4B-GGUF) | [llama.cpp c7a20095](https://github.com/shan18/llama.cpp/tree/c7a2009584dce855eb7dece379010e89f1ceb521), two loops, F16 cache |
| `qwen4` | Qwen 4 35B-A3B UD-IQ1_S | llama.cpp b13494 |
| `inkling` | Inkling 2 Mini UD-IQ2_XXS | llama.cpp b13494 |
| `gemma` | Gemma 4 E4B 4-bit | mlx-serve 26.12.6 |
| `gemma-gguf` | Gemma 4 E4B Q4_K_M | llama.cpp b13494 |
| `glimmer` | Muse Glimmer 1.5 30B IQ2_XXS | llama.cpp b13494 |
| `gemma12` | Gemma 4 12B 4-bit, optional | mlx-serve 26.12.6 |

```sh
python3 -B bench/test_bugfix.py
python3 -B bench/bugfix_run.py qwen4 "$QWEN4_DIR" --check
python3 -B bench/bugfix_run.py qwen4 "$QWEN4_DIR"
```

`--check` verifies the host, engine path, file sizes and memory admission. Run one model at a time. Add `--idle-only` for a background invocation after 15 minutes without input. It stops on input, memory pressure or more than 192 MiB of system swap growth. A slow run can take several invocations. Rerun the same command to resume clean checkpoints. CPU expert placement and GPU placement have separate checkpoints. The runner requires normal pressure, 2 GiB of headroom over resident weights, and at most 1 GiB of existing swap for packs with at least 6 GiB resident.

The optional `--mapped-cpu` profile runs GGUF on four CPU threads with file-backed weights, lazy reads, no repacking or GPU offload, and batches of 64 split into 32-token microbatches. It requires 5 GiB available at launch. Unlike a resident load it can run with existing swap. The monitor stops it below 2 GiB available, on pressure, or above 192 MiB of swap growth. Disk reads can dominate latency. Each placement has separate checkpoints. For `gemma-gguf`, supply the folder with Noodle’s `model.gguf` from [the pinned Unsloth revision](https://huggingface.co/unsloth/gemma-4-E4B-it-GGUF/blob/bfc15c382204943c3a8fff0c750b94ae2364d7a3/gemma-4-E4B-it-Q4_K_M.gguf).

Answers stay under `benchmarks/private/python-bugfix-v1` in the Noodle home. Only after replaying every graded answer does the runner atomically write a summary under `benchmarks/bugfix`. The six outcome codes mean unresolved (0), passed immediately (1), or passed on retry (2). The Models library loads new summaries on open and watches the worker’s existing `benchmarks/bugfix` directory while visible. For Dory, build the linked fork following [NVIDIA’s instructions](https://huggingface.co/nvidia/NVIDIA-Nemotron-Labs-Dory2.0-4B-GGUF) and install its executable at `models/llama-dory/dory-c7a20095/llama-server` under the Noodle home. Only Macs with this separate executable can receive a Dory recommendation.

For an idle job, pass a private JSON object mapping `frog`, `dory`, `gemma`, `gemma-gguf`, `inkling` and `qwen4` to their absolute pack directories. Run `python3 -B bench/bugfix_batch.py "$CONFIG"` from a scheduler. Each invocation waits for the next scheduled run if the Mac has seen input in the last 15 minutes. It resumes one unfinished family, rotates after each attempt and stops scheduling inference once all five have completed. A completed Gemma variant counts only for its own weights in the app. The batch writes `benchmarks/bugfix-status.json` and a local, replayed `benchmarks/m4-bugfix.json`. It never edits a checkout or sends results over the network.

Run `python3 -B bench/bugfix_export.py` from a source checkout to replay the completed summaries and update `app/Sources/NoodleApp/Resources/m4-bugfix.json`. Review the file before committing. The app bundles this file and the static website exports the same data at `/data/m4-bugfix.json`. An empty array means there are no published runs.

### Optional publisher on the measurement Mac

The private launch agent runs `bench/bugfix_idle.py` at login and every 15 minutes. It checks the mounted volume UUID, input inactivity, CPU load, memory pressure and the build queue. The helper runs from a private directory containing the benchmark scripts, the two catalog files, `paths.json`, a copy of its launch plist and a private `config.json`. The config specifies the volume mount point (`mount`), its UUID (`volume`), tool directories (`toolPaths`), Cloudflare account ID (`account`), approved production deployment ID (`deployment`) and reviewed source commit (`commit`). Keep credentials out of these files.

Only the measurement Mac uses `bench/bugfix_publish.py`. Prepare `publication/` there from the deployed site plus reviewed benchmark changes, the app data resource, plugin skills and secret-scan config. Install locked website dependencies ahead of time. The publisher replays all completed answers, writes aggregates to this copy, builds and tests the pages, scans the output and checks the signed appcast and production deployment before using Wrangler. It requires authenticated Pages access. A failed upload stays pending in `publication.json` and retries on a later idle check. If production changes independently, review a new site snapshot before resuming. The job retires only after all five families finish and the public data matches. These scripts never publish app binaries or push Git branches.

A pick must fit beside running containers and solve at least five fixes with four on the first attempt. Rank by fixes, first attempts, installation, decode speed and estimated memory in that order. A qualifying downloadable model appears in All. On this Mac only considers installed models. Auto Optimize requests thinking, 2,048 reply tokens and no tools. Noodle still chooses placement at launch according to available memory.
