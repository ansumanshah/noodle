# Local models

`noodle model` serves MLX and most GGUF models through a pinned
[mlx-serve](https://github.com/ddalcu/mlx-serve) runtime. Selected GGUF models run
through a separate [llama.cpp runtime](overview.md#0025-local-inference-engines).
Both run on Apple silicon. Model commands and the Models page work with the
container daemon off.

```sh
noodle model run qwen3-0.6b-mlx
noodle model run qwen3.5-4b "Hello"
```

Catalog entries and their pinned revisions live in
`Sources/NoodleCLI/Commands/Models/ModelCatalog.swift`. The first start of a model that uses mlx-serve downloads its runtime
archive. Noodle verifies its pinned size and SHA-256, extracts the whole tree
atomically into `NOODLE_HOME/models/mlx-serve/<version>/` and runs it in place.
Bundled libraries load relative to the executable. No runtime is bundled with
Noodle or built locally, and no Python environment is installed. Failed downloads
report their URL. Interrupted stages and superseded runtimes are cleaned up;
retired Python environments and separate GGUF runtime folders are removed.
The archive's licenses and NOTICE remain beside the executable.

Type `/exit` to leave CLI chat. Add a prompt after the model ID for one reply.
The Models page streams replies; Cancel response cancels that request and
preserves its partial reply without stopping other clients.

## Model folder

Weights live in `NOODLE_HOME/models/weights` by default. To keep them elsewhere,
such as an external drive, pick a folder in Settings > Models or run:

```sh
noodle model location /Volumes/Drive/models   # install and look for models here
noodle model location                         # print the current folder
noodle model location --reset                 # back to the default
```

The choice is saved in `NOODLE_HOME/models/location.json` and shared by the CLI,
daemon and app. The folder must exist and be writable. Changing it moves nothing:
models already installed stay in the old folder and leave the list until you
switch back or import them again. Staging and partial downloads go in hidden
folders inside the chosen folder, so installs stay a rename on the same volume.
If the folder is missing, for example because its drive is unplugged, pulls and
imports fail with an error and Noodle never creates the folder, so weights never
land on the startup disk by mistake.

Use `noodle model catalog` to see the catalog, `noodle model pull qwen3-0.6b-mlx`
to download separately, or `noodle model serve qwen3-0.6b-mlx` to start only the API.
`catalog` names each model's license, and `pull` prints it before the first byte. In the app a license that limits
who may use the model (`LicenseRef-` in the catalog, today LTX 2.5 video and LFM3 Audio) asks before the download starts,
and `docker model pull` refuses it and names the `noodle model pull` command to run instead.
For another compatible text model, import a GGUF file or an MLX model folder:

```sh
noodle model import path/to/model.gguf my-gguf
noodle model import path/to/mlx-folder my-mlx
```

Public Hugging Face repositories with a single-file GGUF can be pulled directly:

```sh
noodle model pull hf.co/bartowski/Llama-3.2-1B-Instruct-GGUF:Q4_K_M --progress-json
noodle model run hf.co/bartowski/Llama-3.2-1B-Instruct-GGUF:Q4_K_M "Hello"
```

The form is `hf.co/<org>/<repo>[:<quant>]`. Quantization matching is case
insensitive and matches the whole token. Without a tag, Noodle prefers Q4_K_M,
then the smallest GGUF by byte size. Projection files and recognized
MTP, DFlash, EAGLE3 and DSpark draft sidecars are skipped. Repositories
without runnable GGUF weights, missing requested quantizations and split GGUF
shards are rejected with an error. Safetensors repositories still need a local
MLX import. These pulls do not authenticate to private or gated repositories.

Noodle reads the commit and each file's `lfs.sha256` from the
[Hub model metadata API](https://huggingface.co/docs/hub/api), downloads over HTTPS
at that commit, and verifies the SHA-256 before installation. The weights and
receipt become visible together through the existing atomic install path.
The receipt records the model ID, commit, filename, size and SHA-256 under
`models/weights/huggingface/<id-hash>/receipt.json`. `list`, `serve`, `run` and `rm`
accept the same `hf.co/` ID. Pulling an installed ID checks its saved checksum;
remove it first to select weights from a newer Hub revision.

Imports copy data into Noodle's store. MLX imports require a config and
Safetensors weights in a folder, plus a tokenizer (`tokenizer.json`,
`tokenizer.model`, or `vocab.json` with `merges.txt`, which Qwen3-ASR ships). A
`kokoro` pack needs no tokenizer but must have `model.safetensors` and
`voices.safetensors`. The folder is flat except for one allowed subfolder,
`g2p/`, which may hold `.json` files (Kokoro's phoneme tables). Other
subfolders, symlinks (files or folders), escaping shard references and
executable Python files are not imported. Architecture support still depends
on the selected upstream runtime; an accepted folder is not a promise that every
Hugging Face architecture can run. Noodle does not enable remote model code.

`noodle model pull qwen3-0.6b-mlx --progress-json` emits one JSON object per line
with `phase`, `receivedBytes`, and `totalBytes`. The phases are `downloading`,
`verifying`, and `installed`. MLX progress aggregates all files. Installation is
atomic and completes only after every checksum passes. An interrupted download
starts again on retry; durable pause/resume is not implemented.

The base URL is `http://models.noodle.local/v1` while the daemon routes names (see below). `noodle model endpoint` prints it; the direct `http://127.0.0.1:11345/v1` is the fallback when names are off (`NOODLE_LOCAL_NAMES=0`) or the route is unavailable. Use the model name and API
key from `noodle model endpoint --json` in your client. CLI and store IDs retain
the `hf.co/` prefix; the runtime's request name for those entries is
`<org>/<repo>:<QUANT>`, which `endpoint` reports. Local import and catalog IDs
are unchanged.

`serve <id>` preloads that model and makes it the selected/default model. Serving
another installed model reuses the process, port and key. The runtime keeps an
LRU resident set, with its default limit of three models and automatic memory
admission. Inactive models can be evicted to fit another model. Requests name
their model explicitly, and an evicted model loads again when requested.

## Runtime launch

The private discovery view points at Noodle's weights; it never copies them.
MLX entries are directory links. GGUF entries are directories containing a
`model.gguf` link. Hub entries use a separate root so an organization name cannot
collide with a local model name. Both roots are supplied to the same process:

```sh
mlx-serve --model-dir <home>/models/mlx-home/models \
  --model-dir <home>/models/mlx-home/huggingface --serve --host <host> --port <port> \
  --api-key-env NOODLE_MODEL_API_KEY --api-key-strict \
  --prefix-cache-mem <RAM/32, 256 MB to 2 GB> --prefix-cache-disk <10% of free space, 2 to 32 GB> \
  --llama-cache-entries 1 --ctx-size <32768; 16384 for GGUF below 16 GB> --allow-origins "*" [--no-splash] --no-plugins --log-file off \
  [--idle-evict-secs <keep-alive seconds>]
```

The prompt cache on disk survives a restart. With mlx-serve 26.12.6, Qwen3 0.6B 4-bit and these flags on a busy M4
(2026-12-22), a 2,755-token prompt reused 2,741 tokens after each of two restarts: first word in 0.25 s and 0.12 s,
against 1.13 s cold and 1.06 s with the cache folder deleted. Chats that begin the same share files through hard links,
so measure the folder with `du`, not by adding file sizes.

The host is always explicit: `127.0.0.1`, or the validated VM bridge selected by
`--workloads`. `--api-key-strict` requires the session key from loopback too.
The key travels through the environment, never argv. The port, base URL and key
stay stable while models change. A different address or idle policy requires
stopping the shared process first.

`noodle model _exec` stays alive as the runtime's parent in the same process group, so
Stop still reaches both. If the runtime exits without a stop request it restarts after
1, 2, 4 ... 30 s and reloads the selected model; the fifth crash within ten minutes
gives up, and a runtime that exits before it ever answered is not restarted. `model status --json` reports `restarts` and `lastCrash` (the last ~20 log
lines). A request the engine refuses for GPU
memory (HTTP 400) reads "This Mac is short on memory right now" in `model run`;
`LocalModelMemoryRefusal` holds the detection.

The child gets `HOME=<home>/models/mlx-home`. Its SSD prefix cache lands in
`<home>/models/mlx-home/.mlx-serve/kv-cache`, and the user's `~/.mlx-serve`,
plugins and providers are untouched. `MLX_SERVE_*` overrides are cleared.
The MLX prefix cache gets RAM/32, clamped to 256 MB through 2 GB, plus a 2 GB
SSD tier for supported pure-attention models. GGUF uses the embedded engine's
sequence cache, limited to one entry to bound its per-model KV allocation.
On mlx-serve, Noodle passes `--ctx-size 32768` (16384 for a GGUF model on a Mac under 16 GB; upstream
defaults to the model maximum, 8192 for GGUF), because coding agents send 15,000 to 25,000 tokens before
the first word. mlx-serve (26.12.6, and upstream HEAD) ignores `--llama-cache-entries` and `--llama-kv-quant` for models it loads from
the model folders, so a GGUF there reserves 4 sequences of that size in F16. A GGUF whose weights plus that cache
(layers x KV heads x key and value size from its header, x 4 x the window) exceed the model memory budget therefore
starts on llama.cpp instead, with one slot and a q8_0 cache; a model with a sliding window stays on mlx-serve.
No KV quantization
override is passed. Resident memory and model admission use runtime defaults;
Noodle does not pass `--os-reserve-gib`. The runtime holds its power assertion while loading or
generating, so an idle process does not prevent Mac sleep.

A GGUF whose `general.architecture` mlx-serve cannot run (`qwen4exp`, `inkling2_loop`), and Muse Glimmer 1.5 (`muse-glimmer`), start on
pinned upstream llama.cpp instead ([ADR 0025](overview.md#0025-local-inference-engines)):
one `llama-server` per model, the key from `--api-key-file`, readiness from `/health`,
and no rescan, load or unload calls. Only one engine runs at a time. While either
engine runs, its supervisor polls `kern.memorystatus_vm_pressure_level` once a second
and stops the server after 4 s critical, or at warning with over 1 GB of swap growth.

Expert split, decided at each launch: `--n-cpu-moe` is the fewest layers whose experts must stay on
the CPU for the rest of the GPU part (every shard but the on-disk n-gram table) to fit in memory
available at launch with 3 GiB spare, and under two thirds of RAM with 1 GiB spare for KV and compute
buffers. Per-layer expert sizes come from the GGUF
tensor list. Under memory pressure or with an unreadable size it is the tier: 99 (every layer) at
16 GB, 4 from 24 GB. When nothing fits, it is the tier or every expert layer, whichever is larger. Partial splits have not been benched for speed beyond the
10-layer rows in [16gb-big-models.md](../performance/16gb-big-models.md).

Context (`-c`, shared by llama-server's slots): Qwen 4 32K, 128K from 48 GB. Inkling 2 16K at 16 GB,
32K from 24 GB. Both KV caches are q8_0.

### Prompts saved on disk by llama.cpp

`--cache-disk <home>/models/llama-cache --cache-disk-max-size <MiB>`: a tenth of free space, 2 to 8 GB, and off below
10 GB free (`ModelPromptCache`). The folder is 0700 and `_exec` sets umask 077, because b13494 writes the files with
the default mode (fixed upstream in 35700). llama.cpp removes damaged files and the oldest over the limit. Prompts under
1,024 tokens are not saved. Not used for Dory or voice models. `noodle model cache --clear` empties this folder and the
mlx-serve one, and refuses while a server runs, since a server saves its open chats when it stops.
Stop signals the supervisor only, which passes it on once: b13494 quits without saving on a second signal.

Measured on an M4 with 16 GB (2026-12-31, one run each, same answers), first reply after a restart: OpenFrogNano 4B
Q4_K_M, 3,310 tokens through Noodle, 11.7 s and 2.3 s from disk (206 MB). Qwen 4 UD-IQ1_S with experts on the CPU, 1,558
tokens on llama-server alone, 83 s and 14.5 s (273 MB).

### Reusing repeated text on llama.cpp

`--spec-type ngram-mod` guesses the next words from text already in the chat and throws wrong guesses away. Measured on a
16 GB M4 (2027-01-01) with OpenFrogNano Q4_K_M and ten code rewrites of one file, each scored by running the result:
7 of 10 right with and without it, 119.9 s without and 68.4 s with it (1.1 to 3.3 times as fast per rewrite). The first
five ran on llama.cpp b13494, the rest on b13865. Other builds were running on the Mac at the time. It is on only for that
architecture (`LlamaServer.repeatsText`), and multi-token prediction wins where both apply.

Qwen 4 stays without it: with all experts on the CPU, the same edit took 32.9 s with it and 33.7-37.5 s without, the answer was
identical, and a story was written slightly slower. Two more options were measured on Qwen 4 the same day and left out. Prompt
batches of 1,024 and 2,048 read a 2,124-token prompt at 52.7 and 70.3 tok/s, against 51.0-55.4 at the default 512 and up to
118 in other runs, so the gain is within the noise. `--moe-cache-fit` pushed the Mac into memory pressure and was stopped.

### Prompt reuse on llama.cpp

From the b13007 source, not yet measured. Paths are in llama.cpp at that tag. The pin was b13494 then: the flags
Noodle passes and both architectures were checked in its source (2026-12-13), not run. Its one related change:
older checkpoints are thinned by the min-step spacing before the `--ctx-checkpoints` limit is reached.

- Qwen 4 is a hybrid model: 30 recurrent layers and 10 attention layers with an indexer
  (`src/llama-model.cpp:3444-3458`). The recurrent state cannot be partly rewound, and M-RoPE turns off
  KV shifting (`src/llama-kv-cache.cpp:1249`), so `--cache-reuse` is disabled
  (`tools/server/server-context.cpp:1451-1461`).
- A repeated system prompt and tools are still reused. The server saves context checkpoints at user
  message starts and just before the end of each prompt (`server-context.cpp:4366-4565`). A new
  request takes the common token prefix and restores the newest checkpoint inside it
  (`server-context.cpp:4103`, `:4243`; `server-slot-sched.cpp:13-72`). A prompt that diverges before
  every checkpoint is read again in full.
- A conversation whose slot is wanted by another request moves to the `--cache-ram` prompt cache with
  its checkpoints, and comes back on a similar prompt (`server-context.cpp:1841-1893`,
  `server-slot-sched.cpp:221-280`). With the unified KV pool, idle slots are saved and cleared on each
  new task (`server-context.cpp:3078`).
- An entry larger than the whole cache is skipped, and the slot is cleared anyway
  (`server-slot-sched.cpp:100-107`, `server-context.cpp:1849-1857`). A Qwen 4 checkpoint is about
  63 MiB (30 layers x 548,864 F32 of recurrent state, `src/llama-hparams.cpp:236-275`) and up to 32 are
  kept, about 2 GiB against `--cache-ram 1024`. A long agent chat would then be lost to a side request.
  Noodle passes `--ctx-checkpoints 8`: 425 MiB of KV and indexer at 32K, 63 of state and 8 x 63 is 992 MiB.
- Inkling 2 checkpoints also hold the 40 sliding-window layers, 85 to 210 MiB each, so it gets
  `--ctx-checkpoints 2`: 272 MiB of full-window KV at 16K, plus 85 to 210 MiB of window state in the
  entry and in each of 2 checkpoints, is 527 to 902 MiB. At 32K the worst case is 1,174 MiB, over the limit.
- `--slot-save-path` would not help. It only enables the manual `/slots/{id}?action=save|restore`
  endpoint (`server-context.cpp:5858`), which agents do not call.

Before preloading, Noodle refreshes the discovery links and calls
`POST /v1/models/rescan`, then `POST /v1/load-model` with `default: true`.
A failed preload preserves the previous session selection and key.
Pulls and imports also attempt a rescan when the process is already running.
An unavailable server does not undo an installed download; the next serve
refreshes discovery again.

## Parallel requests

`noodle model parallel [1-16 | --reset]` (Settings > Models > Memory, "Requests at once")
saves `models/parallel.json`. Unset leaves each engine's own default: llama.cpp 4 slots
(they share one KV pool, so extra slots cost compute buffers, not KV) and mlx-serve 1.
A value is passed as `-np N` (llama-server) or `--max-concurrent N` (mlx-serve). It is a
launch argument, so it applies the next time a model server starts. It affects llama-server
(with `--kv-unified`, which an explicit `-np` would otherwise turn off, cutting each slot to n_ctx/N)
and MLX models; GGUF models served inside mlx-serve are not affected.

## Splash

`noodle model splash [on | off | get <model> | --json]` (Settings > Models > Splash) saves `models/splash.json`, off by
default. Off passes `--no-splash`. Splash answers a request for JSON mode, forced tool calls, embeddings, penalties or a
reasoning limit with an error that says to turn it off. It runs on M3 or newer with macOS 26.4, and Noodle offers it from
32 GB (`ModelSplash.Mac`). Only four families have a companion seen loading upstream; each is pinned by revision and
SHA-256 in `ModelSplash.companions`, stored in `<models folder>/.splash/<repo>` and linked into
`mlx-home/.mlx-serve/drafters`, where mlx-serve looks. Without its companion a model stays on MLX. The companion is not in
Noodle's own memory estimate; `--max-resident-mem` covers it. No speed measured here: the test Mac has 16 GB.

## Idle eviction and stop

`run` and `serve` accept `--keep-alive`; `NOODLE_MODEL_KEEP_ALIVE` supplies the
value when the flag is absent. Below both sits a saved choice in
`models/keep-alive.json` (`noodle model keep-alive <duration> | --reset`, and
Settings > Models > Memory with 30 seconds, 5 minutes, 1 hour and Keep loaded).
Precedence is flag, then environment, then saved choice, then five minutes, for both formats.
`--idle-evict-secs` is a launch argument, so a saved change applies the next time
a model server starts; a running server keeps its value until `noodle model stop`
(the Unload Now button runs it). The saved choice never conflicts with a running
server, because only an explicit flag is compared against it:

```sh
noodle model serve qwen3.5-4b --keep-alive 1h
noodle model serve qwen3-0.6b-mlx --keep-alive -1
```

Durations follow Ollama's convention. Positive durations round up to whole
seconds; zero means one idle second; a negative duration omits the eviction
flag. The runtime tracks active requests and unloads unused models. Its server,
model listing, URL and key remain available, and the next request reloads the
model. The policy applies to the shared process rather than one format.

### Pin and memory guard

`noodle model pin <id>` / `unpin <id>` store the id in `<root>/models/pinned.json`
(`ModelPinSetting`); the app's model card has a "Never unload" toggle. A pinned
model launches without an idle-eviction flag, and pinning a running model
restarts the server to apply it. `noodle model status` prints `Pinned`.

A pin changes the idle-eviction launch argument, so it applies the next time the
server starts (no restart is forced), and on mlx-serve it covers every model in
that server because the runtime has one idle policy per process.

`ModelMemoryGuard` runs in the runner's memory thread, which samples once a
second only while a model may be loaded; after an idle unload or a guard unload
it waits on the log file with no wakeups. For mlx-serve only, it unloads the
model through `/v1/unload-model` when swap grew over 512 MB since the last load,
or pressure is critical; a pinned model only at critical. Warning pressure alone
does not count: it is common on 16 GB and would unload after every reply. The
guard first asks `GET /metrics.json` (Noodle starts mlx-serve with `--metrics`)
and unloads only when `requests_running` and `requests_waiting` are both 0; an
unreachable or unreadable answer counts as busy, and a failed unload falls
through to the watchdog. After an unload it waits one second so the server's own
log line is not mistaken for a request. Status says "Unloaded to free memory; it
reloads on the next message" until the next request. llama-server logs nothing
while generating and has no in-place unload, so it is not guarded: its own
`--sleep-idle-seconds` frees the model when idle, and the watchdog still stops a
busy server that stays critical for 4 s or grows swap over 1 GB. Pressure, swap
and the in-flight answer are inputs to a pure function, so the unit tests need
no real pressure.

`noodle model stop` unloads the selected model through `/v1/unload-model`. If
other models remain loaded, the process and key stay live and status selects a
remaining model. If none remain loaded, Noodle stops the process and removes its
session and key. `status` describes the selected model; `list` describes weights
installed in the store. Removing the selected or another resident model is
refused until it has been stopped. For imports, `rm` deletes only Noodle's copy.

## One memory budget with the VM

`ModelMemoryBudget` (`NoodleModels`) holds the one figure: installed memory minus 3 GiB for macOS and 2 GiB of headroom, in decimal GB (11 GB at 16 GB, never under 3 GB). Running containers keep what the guest uses plus the balloon's headroom, capped at the VM helper's footprint; with none running they keep nothing. A model needs weights x 1.15 + 0.5 GB, or weights + context cache + 0.5 GB when that is more: the 15% stands in for the cache, so the two are never added.

The cache is known for a GGUF whose header gives layers, KV heads and sizes (`LlamaServer.contextCost`). On llama.cpp it is one q8_0 pool of the whole context, shared by every slot; on mlx-serve it is four F16 contexts. It stays unknown, with the 15%, for MLX models, models not downloaded yet, sliding-window models (Gemma 4) and hybrid ones (Qwen 3.5, Qwen 4). Measured 2026-12-22 on a 16 GB M4: Qwen3 0.6B Q4_K_M on llama.cpp with 32K tokens holds 2.59 GB; the weights alone gave 0.96 GB, the estimate is now 2.89 GB.

- Before a download (`pull`, catalog or Hugging Face): refused only when too big for this Mac, with the reason and the largest catalog chat model that fits. A download needs no memory, so containers are not counted.
- Before a load (`serve`, `run`): the VM first gives memory back (`POST /noodle/vm/reclaim`: an idle VM sleeps, a VM with containers balloons unless its guest is busy; no container is stopped). If the model still does not fit, one with a known cache loads with the largest context that does (halved, down to 4,096 tokens), and any other mlx-serve model that fits without the 15% margin loads with half; otherwise it is refused. The cache only shrinks the context: a model that fits by its weights and the 15% is never refused because of it. `NOODLE_MODEL_BUDGET=off` skips both checks.
- A load that still runs out: `serve` restarts the server with half the context and tries again, down to 4,096. This covers a GGUF whose context could not be allocated (mlx-serve answers `SessionCreateFailed` and refuses that model until it restarts; llama-server logs the failed allocation and exits), and one more try after the memory watchdog stopped a load, when halving saves 512 MB or more. mlx-serve's own "not enough free memory" refusal counts the weights only, so a smaller context cannot help it: the chat waits and asks again as before. MLX models reserve no context at load. Nothing steps down while another model is loaded in the same server.
- In a chat, a request that finds its unloaded model no longer fits on mlx-serve does the same through `noodle model _smaller-context`. llama-server is different: if it cannot load again after an idle unload, it restarts with the same context. `status --json` reports `fullContextTokens` while the context is reduced, and the chat shows it. The next start tries the full context again.
- A size a person chose is a floor for all of this: "History kept" in the chat's settings, or `serve --min-context TOKENS`. A model running with less than that is loaded again with its full context, unless another model is loaded in the same server.
- Containers growing: at memory warning the loaded model's watcher reclaims once per episode, and if the model no longer fits beside the containers, `noodle model status` says so. No timer runs for this; it rides the watcher that already polls while a model is loaded.
- mlx-serve gets `--max-resident-mem`: the budget, never above two thirds of memory.

Not checked: models with `residentBytes` (streamed from disk, measured beside a VM) and image and video models.

`noodle memory reclaim` stops the model the same way once the runner's log has been quiet for `--idle` seconds. The log is written by every request, so it stands in for the last request time that `noodle status --json` reports.

```sh
noodle model status
noodle model logs
noodle model stop
noodle model rm qwen3-0.6b-mlx
```

## Embedding and speech models

The catalog carries three models that are served as API only. They have a kind
(`chat`, `embeddings`, `speechToText`, `textToSpeech`), reported by
`LocalModel.kind`. Text to speech also plays in Models > Create (see Create below);
speech to text is used by chat to transcribe attached audio. The Models library shows them under the Embeddings and Speech
chips, and the chat picker, assistants and the first-run recommendation list
only chat models.

| ID | Pack (pinned commit in `ModelCatalog.swift`) | Size | License | Endpoint |
|---|---|---|---|---|
| `qwen3-embedding-0.6b` | `mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ` | 0.34 GB | Apache-2.0 | `/v1/embeddings` |
| `qwen3-asr-0.6b` | `mlx-community/Qwen3-ASR-0.6B-4bit` | 0.71 GB | Apache-2.0 | `/v1/audio/transcriptions` |
| `kokoro-82m` | `ddalcu/Kokoro-82M-MLX-Serve` | 0.36 GB | Apache-2.0 | `/v1/audio/speech` |

mlx-serve recognises them by `config.json`: a `qwen3` embedding pack takes
last-token pooling from its folder name, so the ID keeps the word `embedding`;
`qwen3_asr` is the speech-to-text pack; `kokoro` is the speech pack. The
`mlx-community` Kokoro conversion is not used because it ships per-voice files
and no `model_type`, which mlx-serve does not load. The Kokoro entry is the
layout mlx-serve loads (`model.safetensors`, `voices.safetensors`, `g2p/`).

```sh
curl $BASE/embeddings -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"model":"qwen3-embedding-0.6b","input":"hello"}'
curl $BASE/audio/transcriptions -H "Authorization: Bearer $KEY" -F file=@speech.wav -F model=qwen3-asr-0.6b
curl $BASE/audio/speech -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"model":"kokoro-82m","input":"hello"}' -o speech.wav
```

The Connect page shows the matching sample for the running model. The Docker
Model Runner routes forward `embeddings` and `audio/speech` (JSON, 10 MB body
limit, same key rules). `audio/transcriptions` is not forwarded: it is multipart
and names its model in a form field, which the JSON guard cannot read, so it
answers 404 there. Use the native Models endpoint for transcription.

## Talking to a model

`hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M` (LiquidAI, 1.40 GB, LFM Open License 1.0, English only) hears and speaks. It is two files:
the weights, and `mmproj.gguf` beside them, the part that turns sound into tokens and back. A model with that file runs
on llama.cpp with `--mmproj`, and its server adds a WebSocket at `/v1/realtime` with the event names of OpenAI's
Realtime API: PCM16 mono in and out, turns ended by the client, and tools the client runs. The key goes in the
`Authorization` header, as everywhere else. Text and `input_audio` chat work on `/v1/chat/completions` as usual.

Measured on a 16 GB M4 (2026-12-26, llama.cpp b13494), with 20 short English requests spoken by the Mac's own voice and seven
tools: 17 right, the first sign of an answer 0.72 s after the end of the speech (middle of 20, slowest 0.83 s), 598 MB
footprint after loading and 847 MB after the run. Wrong were "github" (heard as "jethub"), "command S" (only S) and a
plain question that it answered with a tool. Not measured: a person's voice, an accent, noise, long conversations.

Only this pinned entry brings its `mmproj` file. Other `hf.co` pulls still leave it out, so they stay text only.

## Create

Models > Create sits beside Chat. It makes an image, a speech clip or a video from one prompt with an installed generation model. The kind switch lists only kinds with an installed model; with none, the page offers the catalog packs with their size and fit label. Generation models never appear in the chat picker.

| Kind | Catalog pack | Size | License | Endpoint |
|---|---|---|---|---|
| Image | `flux2-klein-4b` (Runpod/FLUX.2-klein-4B-mflux-4bit) | 4.6 GB | Apache-2.0 | `POST /v1/images/generations` |
| Speech | `kokoro-82m` | 0.36 GB | Apache-2.0 | `POST /v1/audio/speech` |
| Video | `ltx-2.5-video` (ddalcu/LTX-2.5-MLX-Serve-4bit) | 41.6 GB | LTX-2 Community License, not open source: paid license above 10 million USD yearly revenue | `POST /v1/video/generations` |

LTX needs 24 GB or more, so 16 GB Macs see it as too big. MiniMax-H3-Image (about 37 GB, 15.9 GB peak) and the H3 video packs do not fit 16 GB and are not in the catalog.

- Requests send `"stream": true`. The server answers with SSE: `progress` events (stage, step, total, and a base64 JPEG `preview` for video when the body asks for `preview: true`), `: keepalive` comments, then one `complete` or `error`. Image results are base64 PNG in `data[0].b64_json`, speech is a base64 WAV, video is raw `rgb8` frames plus optional `pcm_s16le` audio.
- The app muxes video frames and audio into H.264 and AAC `.mp4` with AVAssetWriter, off the main actor.
- Results live in `<home>/models/creations/` with an `index.json`, newest first. Each card has Save, Copy, Show in Finder and Delete. Speech plays inline.
- Before a job starts, a model whose size reads too big for this Mac is refused with a message. A server refusal (`"reason":"memory_refused"` from mlx-serve 26.11.3, or the older message text) shows the memory note instead of an error.
- If the runner is stopped or runs llama.cpp, Create starts mlx-serve with the chosen model; a running mlx-serve loads any installed model by name.
- Pack layout: the importer accepts the subfolders these packs use (`text_encoder`, `transformer`, `vae`, `tokenizer`, `gemma4-12b-ltx-v1`) with only weights, JSON and templates inside; symlinks are refused and code is skipped.

Measured on a 16 GB M4 with mlx-serve 26.11.3: a 1024 x 1024 FLUX.2 klein image at 4 steps took 64 s end to end including model load, peak runtime footprint 7.45 GB. A 3.45 s Kokoro clip took 0.8 s, peak footprint 2.3 GB.

## API shapes

The shared runtime serves these endpoints natively, under the same base URL and key:

- `/v1/chat/completions` (OpenAI Chat Completions)
- `/v1/responses` (OpenAI Responses)
- `/v1/messages` (Anthropic Messages)

mlx-serve accepts the key as a Bearer token or `x-api-key`. Noodle does not
translate between these API shapes.

```sh
curl http://models.noodle.local/v1/messages -H "Authorization: Bearer <key>" -H "anthropic-version: 2023-06-01" -H "Content-Type: application/json" \
  -d '{"model":"<id>","max_tokens":64,"messages":[{"role":"user","content":"hi"}]}'
```

The upstream runtime also exposes Ollama routes under `/api`. These routes have not passed Noodle acceptance; Noodle's own pull and import commands continue to own its model store.

## Models workspace

The desktop workspace has Chat, Library, Downloads and Connections tabs. Follow-up messages include completed exchanges from the current conversation. Cancelled or failed partial responses remain visible and are excluded from subsequent model context. New Chat starts a separate conversation. Local history is private and bounded to 30 nonempty conversations, 100 messages and 256 KiB of text per conversation. Invalid saved history is preserved and new messages stay in memory with a visible warning.

Downloads show byte progress and checksum verification. Cancel Download stops the owned request, waits for cleanup and refreshes the catalog. Retry restarts an interrupted transfer. Imports accept GGUF files or MLX folders; Remove deletes only Noodle's copy after confirmation.

Response metrics use a monotonic clock and server-reported token counts. `tok/s avg` includes the initial wait. It is not a GPU decode benchmark. No GPU-use reading is fabricated when the runtime does not provide one.

## Chat inputs

Chat takes images, one video and one audio clip per message (images: up to four). The attach button, paste and drag into the message box all accept them; a card-level drop target is avoided because it blanks offscreen renders, so drops go through the text view. Each kind is offered only when the running model reads it. The app asks `GET /v1/models` and reads `input_modalities` (`image`, `video`, `audio`) for the running row; `vision` in `capabilities` also counts as images. The `video` and `audio` entries in `capabilities` describe generation engines and are not used.

| Input | Reduction in the app | Wire shape |
|---|---|---|
| Image | long side at most 1024 px, JPEG | `image_url` part with a `data:image/jpeg;base64,` URL |
| Video | AVFoundation frames at about 1 per second, at most 32, long side 512 px, JPEG | `video_url` part: `{"frames": [data URLs], "fps": n}` |
| Audio | converted to 16 kHz mono 16-bit WAV, refused above 5 minutes (about 9.6 MB) | `input_audio` part: `{"data": base64, "format": "wav"}` |

mlx-serve has no video codec, so frame extraction is the client's job. A media-only message sends no empty text part, and a message with only attachments can be sent.

When the model cannot hear audio but a speech-to-text model (kind `speechToText`, for example `qwen3-asr-0.6b`) is installed, the app posts the WAV to the running server's `/v1/audio/transcriptions` with that model's ID, then sends the transcript as text after a `[Transcribed from <file name>]` note. Without either, the audio button is disabled and its tooltip says why. Recording from the microphone is not part of chat.

History keeps references only, under `<home>/models/chat-attachments/`: `<uuid>.jpg` for an image, `<uuid>.vid` for a video (JSON with the duration and the JPEG frames), `<uuid>.wav` for audio. Deleting a message or conversation removes files nothing else points at. Edit and resend, Regenerate and Retry after a model switch keep a message's attachments. A retried audio message is transcribed again, and its note then names the file generically because the original file name is not stored.

## Reaching Models from anywhere

Control-Option-Space opens the Models chat with the message box focused. It is a Carbon hot key, so it needs no Accessibility permission, and it works while the window is closed: the menu bar copy relaunches the full app on the chat page with `--focus-composer`. Settings > Appearance > Shortcut turns it off (default on, `quickAskHotKey` in user defaults). Registering the key adds no measurable memory.

App Intents appear in Shortcuts and Spotlight through `NoodleShortcuts`:

- Ask Noodle takes a text prompt, sends it to the running model's local endpoint and returns the answer as text. With no model running it starts the model picked in Models, and fails with a plain message when none is installed.
- Open Noodle Chat does what the hot key does.

## Use from other devices

Off by default. Settings > Models > Network, or `noodle model network on|off`, saves `models/network.json`. The server reads it at launch, so changing it restarts a running server (the command says so). With it on, the runtime binds `0.0.0.0` (the same port, and the VM bridge still works) and still runs `--api-key-env NOODLE_MODEL_API_KEY --api-key-strict`. Noodle does not use the runtime's `--lan-share` or Bonjour, which only work with no key.

The runtime's auth gate (`auth.zig`, `router.zig`) requires the key from every non-loopback peer on every route, including the index and metrics pages. Only `GET /health` and CORS preflight answer without it.

The key is one 64-character hex value, generated on first use and kept in `models/key` and `models/auth.header` (0600). It survives stop and restart. `noodle model key` prints it; `noodle model key --rotate` or "New Key" in Settings replaces it and restarts a running server, because the runtime reads the key at launch. Other devices use `http://<LocalHostName>.local:<port>/v1` (also shown as the Mac's IPv4 address) as an OpenAI base URL with the key as the API key. `noodle model endpoint` prints the network address when the setting is on. The plain HTTP address is unchanged and its traffic is cleartext on the local network.

### HTTPS for other devices

With network access on, the server's supervisor process (`ModelHTTPSRelay`, started in `ModelRunner.supervise`) also listens with TLS on the model port plus one (11346 by default), on every IPv4 interface (the server binds 0.0.0.0 only), and relays bytes both ways to the server. HTTPS is set up once, at server start: a server started before the Mac has a name or a network address has no HTTPS until it is restarted. The relay claims its port as a Noodle-owned port, refuses every connection until the runtime it started is alive and has answered (so another program that takes the model port while the runtime is down never receives a key), reaches the server only over the loopback interface with no proxy (the Mac's own LAN address routes there), and keeps the handshake timer running until the client's first byte so silent connections cannot hold the 64 slots. It exists only while the setting is on and a server runs; nothing runs in `noodled`, and it uses no timers while idle (one timer per new connection, 10 s, until its first byte). It caps open connections at 64, forwards a chunk at a time so a slow reader slows the sender, passes half-closes through, and closes with the server. If it cannot start (port busy, no network address, certificate failure) the server keeps running and `noodle model status`, `endpoint` and `network` print why HTTPS is off. Loopback stays plain HTTP.

The relay answers one request itself: `GET /chat` gets the phone chat page (`ModelPhonePage`), without a key. The page is static and holds no secret. Settings shows it as a QR code (`ModelPhoneSheet`) whose link carries the key in the `#fragment`, which browsers do not send; the page moves it to `localStorage` and drops it from the address. Its requests go to the server's own key check, its content security policy allows connections to the same origin only, and model text is set as `textContent`.

`noodle model network tailscale on` (the phone sheet's "Use Tailscale" switch, `ModelTailscale`) asks the Tailscale already on the Mac to publish this relay inside the tailnet: `tailscale serve --bg --https=11347 https+insecure://127.0.0.1:<https port>`. Tailscale ends TLS with a certificate devices already trust and proxies over loopback to the relay, so the key check is unchanged. Funnel cannot reach port 11347. Noodle refuses to replace someone else's entry on that port. `models/tailscale.json` records the target of its own, and only an entry with that target is replaced or removed. The supervisor publishes when its relay starts and removes the entry before the relay stops, so no other program that later takes the relay's port is sent requests with the key; only a supervisor killed outright leaves it, until the next start, `tailscale off`, `network off` or uninstall. If removal fails, the record stays and the command prints the `tailscale` command to run. It needs HTTPS certificates turned on for the tailnet, checked first because `tailscale serve` would otherwise wait. Turning it on opens the page once from the Mac, because Tailscale fetches the certificate on the first visit (39 s measured).

`noodle model endpoint` and `noodle model network` (text and `--json`) then add `httpsBaseURL` (`https://<host>.local:<port>/v1`), `httpsBaseURLByAddress`, `caCertificate` (the file to trust), `tailscaleBaseURL` and `httpsNote` (why it is off); existing fields are unchanged. A device must trust that file first. Noodle never changes any keychain or trust setting.

The relay reaches the server through this Mac's own LAN address, not loopback, so the server sees a non-loopback peer and applies the same key check a device on the plain HTTP address gets. Loopback is not equal: mlx-serve (`router.zig`, `listen.zig`) exempts loopback from the key only without `--api-key-strict`, but its startup responder answers `/v1/load-progress` without a key to a loopback peer while a model loads, and llama-server (`server-http.cpp`) applies its Host-name check (DNS-rebinding guard) only to loopback connections, so a relayed `Host: <name>.local` would be refused there. Every other route needs the key from every peer on both engines; llama-server has no loopback exemption, and `/health` plus its web UI assets answer without it.

The certificates come from their own authority in `tls/model-lan/` (never the localhost or noodle.local ones), name constraints allow only this Mac's exact `<name>.local` (the constraint also matches sub-names; the leaf names only the Mac) and the private IPv4 ranges 10/8, 172.16/12 and 192.168/16, and exclude IPv6. The leaf (RSA, 90 days) covers the name and the current private LAN IPv4. It is reissued at server start when either changed or fewer than 60 days remain; the authority (825 days) is replaced when the Mac's name changes or it expires within 30 days, and the server then logs that the new file must be trusted again on other devices (the notice persists until it was shown). The authority and leaf are built in a private folder and swapped in whole, so a failed run leaves the old files and the next start retries; a tool that cannot run never counts as expiry. Both certificate names are fixed (a CN is limited to 64 characters); the Mac's name is in the SAN and the constraint. The name and address printed by `endpoint` are the ones recorded in the session for the running certificate. If the address changes while a server runs, the by-address URL needs a restart; the name keeps working. Keys are mode 0600.

## Named local API

When the same-home daemon is running, Models registers `models.noodle.local` for the live runner and verifies an authenticated request before exposing `namedBaseURL`. Native local-only A and AAAA records point to `127.0.0.1` and `::1`; no hosts-file or resolver edits are needed. IPv4 and IPv6 listeners use the same actual ports. A removed lease can be recreated by an explicit `model endpoint` call. Stop removes the owned lease. Polling status never starts the daemon or creates a route.

The packaged app may request macOS Local Network access before local-name registration is available. The direct local API remains available while that user permission is pending. Noodle supplies a purpose string and does not approve the system prompt automatically.

To keep Models on its direct address, create an empty `models/direct-connection` file inside the Noodle home (`~/.noodle` by default). This home-scoped choice applies to the app and CLI, skips named-route registration and cached-name probes, and releases any lease owned by the model on the next endpoint request. It does not stop the model or change container names. `NOODLE_LOCAL_NAMES=0` also disables model name registration for a command. Remove the marker to permit registration again.

Ports 80 and 443 are preferred. If another app holds them, use the actual fallback port printed in the app, for example `http://models.noodle.local:10080/v1`. The direct `baseURL` remains available and old JSON remains compatible. `.localhost` routes continue to work. A separate authority constrained to `noodle.local` issues branded HTTPS certificates; `noodle names ca noodle.local` prints it and `noodle names trust noodle.local` requests user trust. No certificate is trusted automatically. An explicit bridge-only binding keeps the direct workload URL.

The real resolver, authenticated HTTP/SSE and scoped TLS fixture check is `python3 tests/local-domains.py`. It creates and removes its own temporary home and starts no VM.

## Recent requests

`GET /noodle/models/requests` on the daemon's Docker socket returns the last 200 model calls, newest first, so another app can show them. Containers get 403. It is read-only, held in `noodled`'s memory and empty after a restart. No prompt or reply text is stored.

```sh
curl --unix-socket "${NOODLE_HOME:-$HOME/.noodle}/run/docker.sock" http://localhost/noodle/models/requests
```

The body is `{"requests": [...]}`. Absent fields are omitted.

| Field | Meaning |
|---|---|
| `id` | Counter, unique until `noodled` restarts |
| `started` | Unix seconds |
| `client` | Name read from the User-Agent ("Claude Code", "Cursor"), else the User-Agent itself; "Container · ..." for container calls to Model Runner |
| `userAgent` | As sent, at most 200 characters |
| `route`, `model` | API path without its query, and the model asked for |
| `status` | `running`, `done` or `failed` |
| `httpStatus`, `error` | The reply's status, and the server's `error.type` or `error.code`. Never its message or body, which can quote the prompt |
| `promptTokens`, `outputTokens` | As the server counted them |
| `cachedTokens` | Prompt tokens reused from the prefix cache; above 0 is a hit, absent means the server did not say |
| `firstTokenSeconds` | To the first generated token; streamed replies only |
| `totalSeconds`, `tokensPerSecond` | Whole call, and writing speed |

Requests are recorded where they already pass through `noodled`: the `models.noodle.local` route (the default base URL) and Docker Model Runner. Calls straight to the model port (`127.0.0.1`, `host.docker.internal`) and the HTTPS relay for other devices are not seen.

## Docker Compose and k3s

The simplest way for a container: copy the **Inside containers** address from
Models > Connections in the app. It goes through the Model Runner API, with
nothing to set up, and carries its own key. `host.docker.internal:11345` is refused on purpose
([ADR 0011](overview.md#0011-host-loopback)).

For pods, or an address on the VM's network, opt in to guest access by serving on the Mac address assigned to the VM's NAT
bridge. Keep a container or the managed k3s cluster running while you set up
the listener so the bridge stays active. Find its address from a Noodle
container with networking enabled.

```sh
gateway=$(docker --context noodle run --rm alpine:3.22 awk '$2 == "host.docker.internal" { print $1 }' /etc/hosts)
noodle model stop
noodle model serve qwen3-0.6b-mlx --workloads "$gateway"
noodle model endpoint
```

The shared runtime binds the selected bridge address only; use the printed base
URL on the Mac too. It never binds all host interfaces. The API key is the persistent one in
`models/key`; loading another model preserves it.
For a Compose service use the printed workload endpoint as `OPENAI_BASE_URL` and
supply the key as `OPENAI_API_KEY`. For a k3s pod, use the printed workload base URL and supply the
key from a Kubernetes Secret. The pod needs a route to the selected bridge.

Use the bridge listener with trusted local workloads. It uses HTTP on the VM
network, so credentials and prompts travel in cleartext on that network.
Inference requires the key. Health checks and read-only metadata remain
available according to the selected upstream server's API.

## Upstream files

- mlx-serve `27.1.1` is MIT licensed, with Apache-2.0 Metal kernels
  inside; its `LICENSE-APACHE-2.0` and `NOTICE` ship in the archive. The pin (URL,
  216,641,068 bytes, SHA-256 `f152132b…1d02e5`) is in `Sources/NoodleModels/MLXServeRuntime.swift`.
  Inkling 2 Mini (`inkling2_loop`) needs 26.12.6 or later.
  [Release](https://github.com/ddalcu/mlx-serve/releases/tag/v27.1.1)
- The MLX entry is `mlx-community/Qwen3-0.6B-4bit`, revision
  `73e3e38d981303bc594367cd910ea6eb48349da8`, licensed Apache-2.0.
  [Pinned model](https://huggingface.co/mlx-community/Qwen3-0.6B-4bit/tree/73e3e38d981303bc594367cd910ea6eb48349da8)
- The embedded GGUF engine is llama.cpp, MIT licensed, supplied by the same
  mlx-serve release. Noodle downloads no separate GGUF executable.
- The GGUF catalog entry uses Google's quantization-aware trained Gemma 4 E2B
  Q4_0 weights, licensed Apache-2.0. [Pinned weights](https://huggingface.co/google/gemma-4-E2B-it-qat-q4_0-gguf/blob/347eef722ec7f151f37d1ef0b5c7c77d8de4efcb/gemma-4-E2B_q4_0-it.gguf)

## Verification

The previous vLLM Metal runtime passed model download and hash checks,
authenticated chat/SSE, rejection without a key, four concurrent requests,
JSON-schema output, a forced tool call and `/v1/responses` on an M4 with 16 GiB.
Those probes still need a run against the pinned mlx-serve binary. The catalog
embedding model is checked separately (see Embedding and speech models).

`MLXServeRealBinaryTests` runs the pinned binary on real weights. It installs the
archive through the same verify-and-extract path as the first-use download, discovers
`qwen3-0.6b-mlx` and a supplied GGUF with Noodle's launch arguments and asserts a 401 from localhost
without the key, a streamed chat 200, `/v1/messages` with `x-api-key`, a larger
`cached_tokens` and a faster second response for a repeated long prompt, and
kv-cache files under the Noodle home. It also preloads and prompts the GGUF,
unloads it, and reloads MLX on the same process and key. It is skipped unless `NOODLE_MLX_REAL=1`; the
variables are listed at the top of the test file. Run it outside any sandbox:

```sh
NOODLE_MLX_REAL=1 NOODLE_MLX_HOME=/path/to/scratch/mlx-real \
NOODLE_MLX_ARCHIVE=/path/to/mlx-serve-bin-macos-arm64.tar.gz \
NOODLE_MLX_GGUF=/absolute/path/to/existing-text-model.gguf \
swift test --filter MLXServeRealBinaryTests
```

A real Docker CLI container can also check authenticated MLX inference and
rejection without a key on the selected private VM bridge. The probe image contains
only the repository-built static client; its disposable key travels through stdin.
Run it with `just test-models-mlx-workloads`.
It downloads the pinned model and runtime on first use, then removes its own VM/home.
This does not replace a Compose or k3s pod acceptance test for MLX.

Pin 26.12.6 (archive 135,698,319 bytes, SHA-256 `0fc4cddd1fdb2ec8735685be384a15e49909de6186fb05c8b172ffdd93635fdf`, downloaded and hashed 2026-12-19): every flag in
`MLXServeLaunch` is in its `--help`. `MLXServeRealBinaryTests` passed with the Gemma 4 E2B GGUF as the GGUF fixture.
With the Qwen3 0.6B GGUF it fails on this pin and on 26.12.2 and 26.12.3 alike (four 32K caches, see the backlog).

Pin 26.12.3 (archive 98,355,792 bytes, SHA-256 `e50c47e6a0929af277bfd253fcca515332a48a55d23217db6aeb691c4347af0e`, downloaded and hashed 2026-12-13): every flag in
`MLXServeLaunch` is still parsed by its `main.zig`, checked in source only. `MLXServeRealBinaryTests` and the
`model-workloads` e2e file have not run on it.

Pin 26.12.2 verification (archive 99,060,437 bytes, SHA-256 `1a51266901f533323d1167437d9bbc1c26b1b83beb55b8c3347eee6b11c01689`, matching `MLXServeRuntime.pin`; GGUF check used a Qwen 3 0.6B Q4_K_M file): `MLXServeRealBinaryTests` passed. Every flag in `MLXServeLaunch` is still accepted by `--help`. The `model-workloads` e2e file did not run to completion: the host model port 11345 was held by another Noodle home's model server, so the new runner exited before it answered. Rerun it with that port free. The release adds `--mlx-gguf` (experimental: serve supported GGUF files on MLX, used for Qwen4 GGUFs); Noodle does not pass it.

Pin 26.11.4 verification (archive 98,362,127 bytes, SHA-256 `2079e8649b4a25aed267bf43117ef23b026c833453f0cdd0eff2d328aa1e0832`, matching `MLXServeRuntime.pin`; GGUF check used a Qwen 3 0.6B Q4_K_M file): `MLXServeRealBinaryTests` passed and the `model-workloads` e2e file passed. `bonsai2-27b` on a 16 GB M4: refused by the memory check with normal apps open (needs about 10.0 GB free, 7.2 GB available); with the check skipped it answered at 17.5 tokens per second, footprint 8.3 GB, peak 9.5 GB, and the Mac swapped 4.6 GB. The Inkling packs were not loaded: on a 16 GB M4 the 2.5-bit Inkling 2 Mini pack was refused before load (needs about 12.4 GB free, 6.3 GB available).

Pin 26.11.3 verification (archive 103,345,925 bytes, SHA-256 `a45db31a0a670dc551ed2f220719dc991a2ca13aaae9ec7d2a857625da7f32e4`, matching `MLXServeRuntime.pin`; GGUF check used the Gemma 4 E2B Q4_0 file): `MLXServeRealBinaryTests` passed; `just test-models-mlx-workloads` passed (bridge inference 200, missing key 401); the `model-workloads` e2e file passed; `model-runner-cli-commands-work` passed with `E2E_MODEL_RUNNER_INTEGRATED=1`. `model-runner-works-with-compose-models` failed at its keyless probe (`wget: error getting response: Invalid argument`), the same failure seen on 26.11.2, so it is not a pin regression. One real request per catalog pack on 26.11.3: `qwen3.5-2b` chat, `qwen3.5-4b` chat with an image (`/v1/models` lists `vision`), `qwen3-embedding-0.6b` (1024 dimensions), `qwen3-asr-0.6b` (exact transcript of a 16 kHz WAV), `kokoro-82m` (24 kHz WAV) and `flux2-klein-4b` (512 x 512 PNG, 4 steps).

Offline model-store checks use synthetic weights and never load them:

```sh
NOODLE_BIN="$(swift build --show-bin-path)/noodle" bash tests/models-imports.sh
```

`swift test --filter 'MLX|Model|KeepAlive'` covers keep-alive parsing, shared idle eviction
rounding, direct exec arguments/PID, the MLX pin, verify and atomic install, its
launch arguments and environment, and Hugging Face
metadata and quantization fixtures. It downloads no model weights. Loopback fixtures cover CLI precedence,
stop and HF store integration, and are skipped when listening sockets are denied.
These fixtures do not establish real GGUF/MLX inference or live Hub download acceptance.

The fixture executable is resolved beside the active test bundle, including
release builds and custom scratch paths. `NOODLE_BIN` can select an explicit
executable instead.

`NOODLE_BIN="$(swift build --show-bin-path)/noodle" bash tests/models.sh` uses
a fresh home, fetches the pinned Gemma weights and shared runtime, streams a response, and
checks that stop releases the listener. Build the CLI first. For repeat runs,
`NOODLE_MODELS_GGUF` may point to a copy of the pinned Gemma file; its hash is
still verified. `just e2e model-workloads` checks the same endpoint from a real
Compose service and managed k3s pod, including rejection without a key.

## Docker Model Runner compatibility

The daemon serves Docker Model Runner routes on its Unix socket and an authenticated model-only HTTP facade. Noodle installs Docker's upstream v1.2.10 plugin through the existing pinned lazy-tools path. Its managed stub follows the active Docker context and sets upstream's standard host/proxy variables. Explicit runner settings and foreign plugins are preserved.

Compose `models:` receives a URL containing a private capability and the model name through Docker's own plugin. Containers call that URL at `host.docker.internal`; no separate key variable is needed. The facade binds Mac loopback and explicit VM bridge addresses, claims its port so the Mac loopback relay cannot reach it, and restricts guest callers to inference and read-only metadata. The strict-key backend remains private.

The adapter targets the single `mlx-serve` process, including multiple loaded models on the same port. It uses existing CLI lifecycle commands and authenticated load records. Catalog IDs, public HF references and restricted single-file Hub GGUF artifacts share Noodle's store. Snapshot logs are supported; custom runtime settings and unsupported OCI layouts return explicit errors.

Contract and offline installer checks pass; real VM, live registry download and integrated native inference acceptance remain pending.
