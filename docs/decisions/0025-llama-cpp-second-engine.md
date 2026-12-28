# ADR 0025: llama.cpp as a narrow second model engine

Status: accepted. Adds a second engine for models mlx-serve cannot run.

## Context

Noodle runs every local model on one pinned mlx-serve. Qwen 4 35B-A3B (GGUF architecture `qwen4exp`) does not load on it: mlx-serve 26.11.4 and 26.12.2 stop with `unknown pre-tokenizer type: 'qwen4'`. Its `--mlx-gguf` path reads the whole 21 GB download into memory and froze a 16 GB M4.

Upstream llama.cpp b13007 runs the model on the same Mac. Unsloth's UD-IQ1_S quant comes in two shards: shard 1 is the ~9.8 GB core, shard 2 is an 11.5 GB n-gram table that llama.cpp leaves on disk through mmap. Measured on a 16 GB M4 with normal apps open, this argv answered correctly at 14 to 20 tok/s without memory warnings:

```sh
llama-server -m <shard 1> --host 127.0.0.1 --port <p> -c 8192 -ngl 999 -fa on --jinja \
  -ot per_layer_token_embd=CPU --load-mode mmap --cache-type-k q8_0 --cache-type-v q8_0 --n-cpu-moe 10
```

All layers on the GPU (31 tok/s) and `--spec-type draft-mtp` each pushed the Mac into a memory warning with growing swap. IQ2_XXS exceeds the Metal working set at 16 GB.

## Options

- Splash. Rejected: a Python runtime, M3 or later and macOS 26.4 or later only, and a 0.8 GB draft model.
- Strata. Rejected: its own startup warns that the Mac may stop responding.
- Wait for mlx-serve to support `qwen4exp`. Rejected for now: there is no date.
- Run the pinned upstream llama.cpp release for only the architectures mlx-serve rejects. Chosen.

## Decision

- Noodle pins llama.cpp b13494's official `llama-b13494-bin-macos-arm64.tar.gz` (17,850,180 bytes; b13171 until 2026-12-19, and b13007 until 2026-12-13, which the measurements here used) by size and SHA-256 and installs it the way Noodle installs mlx-serve: downloaded on first use, verified before extraction, extracted whole into `models/llama-server/<version>/` and run in place, unmodified. `MLXServeRuntime.install` serves both pins.
- Routing reads the GGUF header's `general.architecture`. Only `qwen4exp`, `inkling2_loop` and, from 2026-12-19, `muse-glimmer` (it needs llama.cpp b13494, newer than the build inside mlx-serve) go to llama.cpp. Every other model stays on mlx-serve, unchanged.
- A model installed with a projector (`mmproj.gguf` beside its weights, today only LFM3 Audio 2B) goes to llama.cpp too: it is the engine with a spoken conversation on `/v1/realtime`.
- llama-server holds one model per process. Starting a llama.cpp model stops the shared mlx-serve process, and starting any other model stops llama-server. The key is read from the existing key file (`--api-key-file`), never argv. The host, port, network setting, endpoint and process supervision are the same as mlx-serve's.
- `--n-cpu-moe` follows installed memory. At 16 GB it is 99, every expert layer on the CPU: with normal apps, a VM and 3.5 GB of swap in use it was the only setting that loaded, at 10-11 tok/s (20 layers 8-9, 30 layers 6-8). 10 layers reached 14-20 tok/s on a quieter Mac but swapped under that load. 24 GB and more get 4, which is unmeasured and kept conservative; 0 (all GPU) is plausible there but has not been measured. Below 16 GB the catalog does not offer the model and serve refuses it. At launch every expert goes to the GPU (0) instead when the whole model, all shards, plus 3 GiB fits in memory available then (installed minus app, wired and compressed memory) and pressure is normal. Qwen 4 never fits at 16 GB; with 8-10 GiB available, 10 layers, the expert cache and all-GPU with MTP each measured slower than 99.
- Thinking follows the chat's existing toggle, sent as `chat_template_kwargs.enable_thinking`. No `--reasoning-budget` is passed.
- The catalog lists `hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S` at revision `85a51187d937d87d799be9a10fa30732ee31432c` as "Qwen 4 35B · 1-bit", for Macs with 16 GB or more. The fit label counts only shard 1 as resident, not the 21.3 GB download. Gemma 4 E4B stays the 16 GB default.
- Keep-alive applies to llama.cpp too, through llama-server's own `--sleep-idle-seconds` set to the same idle seconds mlx-serve gets. After that long idle it frees the model and keeps the process, port and key; `/health` stays OK and the next request reloads. A negative keep-alive passes no flag. On the pinned b13007 with a 0.6B GGUF, the footprint went from 608 MB loaded to 78 MB asleep, and the next request reloaded and answered at the same speed.
- `--spec-type draft-mtp` is passed only at 24 GB and more (unmeasured there). At 16 GB it pushed the Mac into a memory warning with growing swap.
- No `--cache-reuse`: b13007 disables it for qwen4exp because its memory cannot shift ("cache_reuse is not supported by this context"). A repeated prefix still skips its read-in through the default prompt cache. Slots are not saved to disk: `--slot-save-path` only saves on explicit per-slot API calls, which no client makes.
- A memory watchdog runs in each model server's supervisor, for both engines, while the model may be loaded. Once a second it reads `kern.memorystatus_vm_pressure_level`. It stops the server when pressure stays critical for 4 seconds, or is at least warning and swap has grown by more than 1 GB since the server started or last woke. Once the keep-alive has passed since the runtime log last changed (requests, loads and idle unloads each write a line), it stops polling and waits on the log with no wakeups until the next write. Status then reads "Stopped <model> to keep your Mac responsive: memory ran out".

## Live check, 16 GB M4

Through `noodle model serve` in a temporary home with the verified shards cloned in, under `mem-guard`. With about 4 GB of swap already in use (a browser, other apps and a running Noodle VM), loading the measured 16 GB argv pushed pressure to warning with swap +1.45 GB and, on a second try, +2.1 GB, about 22 s into the load. mem-guard stopped it both times before it answered. The 14 to 20 tok/s above was measured with fewer apps open. Tokens per second, loaded footprint and the idle unload of the 35B model are unmeasured on this tier until a run on a quieter Mac.

## Consequences

- A second upstream release needs its own pin review per Noodle release, alongside mlx-serve.
- Only one engine runs at a time, so switching between a llama.cpp model and any other model reloads.
- At 16 GB the model loads only with little else resident. The watchdog stops it otherwise.
- The watchdog can stop a model that was not the cause, when other apps fill memory. That trade keeps the Mac usable.

## Removal

Delete the second engine (`LlamaServer`, its pin, routing, notice entry and this catalog route) once the pinned mlx-serve runs `qwen4exp` with the n-gram table left on disk on a 16 GB Mac. The watchdog stays.
