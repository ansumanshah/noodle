# Engine benchmark

The included Python harness checks correctness and measures performance of Docker-compatible engines on macOS. It uses the Python standard library and the Docker CLI.

```sh
python3 bench/engine_bench.py doctor --engine orbstack
python3 bench/engine_bench.py run --engine orbstack --quick
```

`just bench` runs the suite against a throwaway Noodle home at 2 CPUs and 8 GiB.

## Suites

| Suite | Measures |
|---|---|
| `correctness` | 12 behaviour checks: exit codes, stream separation, stdin bytes, binds both ways, volumes, ports, DNS, `--network none`, stop signal, logs, cp, build |
| `lifecycle` | `run`, `run --network none`, `exec`, stdout, stdin, build uncached and cached, warm and cold pull, parallel starts |
| `api` | Create, start, wait, delete on `none` and bridge, and exec, straight over the socket |
| `storage` | Bind and volume: `fsync` write, cached read, `O_DIRECT` read, 4 KiB small-file create, stat, read, delete |
| `network` | New HTTP connections with an error count, iperf3 single and parallel when installed |
| `watch` | Host save to guest inotify event, in place and atomic: any event in the folder, and an event naming the file, with misses as failures; atomic-save visibility |
| `compose` | `up` and `down` of three services |
| `devloop` | npm install on a Mac bind mount with a warm named cache, one-line rebuild, and Compose rebuild to a new HTTP response |
| `resources` | Density, daemon and VM helper footprint, idle CPU, sleep and wake |

## Regression runs

Use `just bench --suite lifecycle,api,devloop --warmup 5 --runs 30 --io-runs 1 --devloop-runs 5 --transfer-mb 16`
with nothing else heavy running. Keep the CLI and direct API startup rows
separate. The published targets are 14.2 ms for `cli.run`, 2.55 ms for
`api.lifecycle.bridge`, and 1.26 ms for `api.lifecycle.none`. Use the
`devloop.compose-swap` result for the representative developer loop. The
separate watch, storage and reclaim jobs answer distinct questions.

Use `tests/wake.sh` for the 150 ms wake target. It verifies data-disk release
and a new guest boot ID. Measure the first cold boot separately. Use
`footprint` for daemon, app and VM-helper memory. Keep guest RSS and on-disk
agent size separate.

## Rules for a result you can publish

1. One engine up at a time, plugged in, nothing heavy running. `doctor` reports load, power and stray VMs.
2. Same CPUs and memory on every engine. `compare` prints a warning in bold when they differ.
3. Use at least three passes. The `matrix` command alternates engine order when it manages every engine. For manually started engines, alternate their order between passes.
4. Publish `summary.json` with the report. It holds every sample and every failure.
5. Report ties. A win needs non-overlapping 95 percent intervals, a gap above 5 percent, and the same direction in every pass. A failed test counts as a loss.

Create your own `engines.json`. Entries take `context` or `host`, plus optional `docker`, `procs`, `settle`, and `start` with `env` for an engine the matrix starts and stops itself:

```json
{
  "noodle": {"host": "unix:///tmp/nb/run/docker.sock", "procs": ["noodled"],
             "docker": "build/tools/docker", "start": ["build/Noodle.app/Contents/MacOS/noodled"],
             "env": {"NOODLE_HOME": "/tmp/nb"}},
  "orbstack": {"context": "orbstack", "docker": "build/tools/docker",
                "procs": ["OrbStack Helper"]}
}
```

Build the example paths with `just app tools`. For the Noodle entry, create
`/tmp/nb/vm.json` with `{"cpus": 2, "memory_mib": 8192}` before starting it.
Set the same limits in the comparison engine. Adapt the paths and context to
your installs.

The harness starts and stops entries with a `start` command. With lifecycle
commands for every engine in your file, run `matrix --engines-file engines.json --passes 3`.
For the example above, run one engine per invocation. Start OrbStack before its
run and stop it before running another engine. Repeat each run in alternating
order, then compare the resulting folders.

```sh
python3 bench/engine_bench.py matrix --engines-file engines.json --engines noodle --passes 1
python3 bench/engine_bench.py matrix --engines-file engines.json --engines orbstack --passes 1
python3 bench/engine_bench.py compare build/bench/matrix-*/ --out comparison.md
```

## What it never does

It removes only what is in the run's own `manifest.json`, never prunes, and never removes an image it did not pull. `clean` removes what an interrupted run left. With `--host`, the run uses an isolated Docker config, so your contexts and credentials stay out of it. Reports leave out hostnames, usernames and IP addresses.

Direct runs use `build/bench-work/<engine>/`. Matrix runs use `<matrix --out>/bench-work/<engine>/`. These bind-mount folders are emptied between runs.

## Reading the numbers

- Medians, p95 and a seeded bootstrap 95 percent interval, with host load recorded per measurement.
- Storage is timed by `dd` inside the container, and small files by Node inside the container, so exec overhead stays out.
- `read.cached` is the page cache, not disk speed. `read.direct` is `O_DIRECT` where the mount allows it, and a virtiofs result may still be served by the host's cache.
- `cli.stdout` and `cli.stdin` run through `exec`, so a container start is not counted as transfer time.
- `cli.pull.warm` measures the pull path with the image present. `cli.pull.cold` includes your internet connection.
- `devloop.npm-install` runs `npm install --no-audit --no-fund` in `node:22-alpine`. Express 4.21.2, Lodash 4.17.21 and TypeScript 5.7.3 are pinned. An untimed install creates the lockfile and warms a named npm cache. Each install removes `node_modules` outside the timer, retains the lockfile, and prefers the cache. Registry access is still possible on a cache miss.
- `devloop.rebuild-one-line` warms a Node image build, then changes one app line before each timed `docker build`.
- `devloop.compose-swap` first builds and starts a web service. Each sample changes one line and times `compose up -d --build` until the published HTTP port returns the new build's unique content. A response from the old container does not count.
- Devloop uses 10 samples after 3 warmups per metric, or 2 after 1 with `--quick`. Missing buildx or Compose plugins produce skips for the affected metrics. npm cache volumes, holders, build images and Compose resources are recorded in the run manifest.
