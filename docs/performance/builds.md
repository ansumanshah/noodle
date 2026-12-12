# docker build timings

Measured 2026-12-12 on the Mac mini (M4, 16 GB) with `bench/builds.sh`, which runs the real `docker` CLI against a throwaway `noodled` (own `NOODLE_HOME`, own `DOCKER_CONFIG`, VM at 2 CPUs and 8 GiB, the same as `just bench`) while holding `build-queue --solo`. The daemon was a release `noodled` from the main checkout built that day; the BuildKit image is the pinned moby/buildkit v0.35.0. Raw runs: `docs/performance/builds.tsv` (`bases, mode, fixture, scenario, run, ms`).

## Method

- Fixtures: `bench/fixtures/node-app` (express, lodash, zod; `npm ci --omit=dev`, then `COPY src`) and `bench/fixtures/python-app` (flask, requests; `pip install`, then `COPY app`).
- Modes: **BuildKit** is plain `docker build` (the CLI's built-in BuildKit client, which talks to the native adapter on the Mac). **Classic** is `DOCKER_BUILDKIT=0 docker build`.
- Scenarios: **cold** is `--no-cache` with the base images present; **edit** appends one line to one source file before each run; **nochange** repeats the same build. Each has one untimed warm-up and then 5 timed runs; the table gives the p50 (middle run) and min/max. Wall time is taken around the `docker` process, outside Python start-up.
- Base-image states: **build-pulled** means the first build pulled the base itself (what a user who never runs `docker pull` has). **store-pulled** means `docker pull` ran first. The two give very different BuildKit numbers (below).
- Empty start: a fresh daemon, no images and no build cache, one run on the node fixture. It pulls the BuildKit image, the base and the npm packages.
- Idle: 3 builds, each after 35 s of pause (the adapter lingers 30 s after its last client).
- `docker version` (CLI start plus a daemon round trip) takes 14 ms, which is the floor for any `docker` command.

## Headline numbers (p50 ms of 5)

| Scenario | Fixture | BuildKit build-pulled | BuildKit store-pulled | Classic build-pulled | Classic store-pulled |
|---|---|---|---|---|---|
| cold (bases present) | node | 1562 | 1037 | 2803 | 2793 |
| cold (bases present) | python | 3901 | 3487 | 5051 | 5112 |
| one-file edit | node | 672 | 157 | 1901 | 1901 |
| one-file edit | python | 561 | 160 | 1730 | 1716 |
| no change | node | 647 | 135 | 1896 | 1844 |
| no change | python | 539 | 153 | 1706 | 1704 |
| no change after 35 s idle | node | 2382 | 579 | not run | not run |
| empty start (one run) | node | 22555 | - | 18359 | - |

Full table with min, max and n is in the Raw numbers section. Spread across the 5 runs is small (under 10 percent) except cold python classic (4545 to 5312) and idle runs, which restart the adapter.

## Where the time goes

The BuildKit client prints its progress at the end of a build, so per-line timestamps in `bench/builds.sh` logs only help for classic. Step times in the BuildKit logs (`#N DONE 0.3s`) come from the server. Sums below use those step times plus the wall total; splits finer than the logs give were not instrumented, because this step touched no engine source.

### Classic, no change or one-file edit (1.7 to 1.9 s, same for both base states)

1. **`load metadata` for the base image: 1.2 to 1.3 s** (about 70 percent of the build). The build log shows the step taking 1.3 s on every build, including no-change ones, with the base already in the Noodle store. It is a registry lookup from inside the guest.
2. **Builder start and context hand-off: about 0.3 s** before the first step (the first log line at about 0.14 s, step 1 done at about 0.3 s). This covers the guest stream, builder setup and sending the context.
3. **Export and load into the image store: about 0.2 to 0.25 s** (export step 0.1 s, then 0.1 to 0.23 s from the end of the steps to `Successfully built`).

Edit adds nothing visible: the `COPY` step shows `0.0s`.

### BuildKit, no change or edit, build-pulled (540 to 670 ms)

1. **`load metadata`: 0.3 s.** The base is resolved as `docker.io/library/node@sha256:...`, so the registry is asked. The same build with the base store-pulled shows 0.0 s.
2. **Session start before the first step: about 0.25 s** (first vertex at 237 to 245 ms in the stamped logs).
3. **Export and load: 0.1 s export plus about 0.08 s load.** The store-pulled case spends 0.0 s on export.

### BuildKit, no change or edit, store-pulled (135 to 160 ms)

Almost all fixed cost: 14 ms for the CLI, the rest session setup, a solve with every step cached or 0.0 s, and the image load. The base resolves as `noodle.local/base@sha256:...` from the Mac's store. No single stage in the logs is above 50 ms; this is the floor to beat.

### Adapter restart

After more than 30 s idle the next build restarts the adapter and the guest builder: +440 ms store-pulled (579 ms p50, 311 to 725), +1.7 s build-pulled (2382 ms p50, 2005 to 2606).

### Cold builds

Cold time is the `RUN` command itself: `npm ci` about 0.9 s (node store-pulled 1037 ms minus the 135 ms floor), `pip install` about 3.3 s. The engine adds little there; classic adds its 1.7 s fixed cost on top.

### Top three costs, ranked by ms across the no-change and edit cases

1. Classic base-image metadata round trip: 1200 to 1300 ms per build.
2. BuildKit build-pulled base: about 500 ms per build more than store-pulled (647 vs 135 ms no-change), of which 300 ms is the metadata step.
3. Adapter restart after 30 s idle: 440 ms (store-pulled) to 1700 ms (build-pulled), once per pause.

Next in line: classic builder start about 300 ms, classic export and load about 200 ms.

## Findings to confirm in the source

- `DOCKER_BUILDKIT=0` does not select a different build engine. The CLI says the legacy builder is deprecated, but the output that comes back is BuildKit's (`#10 exporting to docker image format`, then `Successfully built`). Noodle's classic route (`buildImage`) runs BuildKit in the guest per build.
- The difference between build-pulled and store-pulled in BuildKit mode is visible in the logs (`FROM docker.io/...` versus `FROM noodle.local/base@...`) but I did not read why the Mac-side resolver is not used for a base the first build pulled. Treat the cause as a hypothesis.

## After the first two speedups (2026-12-12)

Same method, `PHASES=warm`, RUNS=5, release `noodled` built from this change. Raw runs: `build/bench/builds-after/builds.tsv` (not committed; the full table is below). p50 ms, before then after.

| Scenario | Fixture | BuildKit build-pulled | BuildKit store-pulled | Classic build-pulled | Classic store-pulled |
|---|---|---|---|---|---|
| one-file edit | node | 672 to 188 | 157 to 171 | 1901 to 687 | 1901 to 740 |
| one-file edit | python | 561 to 170 | 160 to 183 | 1730 to 424 | 1716 to 484 |
| no change | node | 647 to 186 | 135 to 149 | 1896 to 689 | 1844 to 724 |
| no change | python | 539 to 143 | 153 to 160 | 1706 to 406 | 1704 to 425 |
| cold (bases present) | node | 1562 to 1155 | 1037 to 1155 | 2803 to 1649 | 2793 to 1788 |
| cold (bases present) | python | 3901 to 3810 | 3487 to 3523 | 5051 to 3819 | 5112 to 4090 |

Store-pulled BuildKit moved by 10 to 25 ms in both directions, which is run-to-run noise on this machine (the daemon is a different build, the neighbours were busy). Classic node stays above the 600 ms target (690 to 740 ms): the base layout tar for `node:22-alpine` is written and unpacked in the guest on every classic build, which is the "classic image load" and "builder start" costs in the ranked list below, not the registry lookup.

### Why a build-pulled base resolved as `docker.io/...@sha256`

The first build's base never reached the Mac's image store. `resolveBuildBase` returned nil for a public base the Mac did not hold ("left to the builder, which caches it"), so BuildKit pulled it in the guest into its own cache. The next build asked again: nothing in the store, nil again, and BuildKit re-resolved the tag against the registry (the 0.3 s `load metadata`). A `docker pull`ed base is in the store, so it came back as `noodle.local/base@sha256:`.

Fix: with `preferLocal` (both builders now), a public base the Mac lacks is pulled on the Mac once, as `docker build` does, and read from the store from then on. If that pull fails (unknown tag or digest, offline) the base is left to the builder, which reports the error exactly as before. Credentialed and loopback registries still go through the Mac only (`isHostOnly`), so credentials never reach the worker. Side effect: the base shows in `docker images`, as with Docker.

### Classic: store lookup, not the native adapter

Classic builds now pass `preferLocal: true`, so a base in the Noodle store goes to the guest in the base layout and `load metadata` has nothing to ask the registry. Routing classic through the native adapter would have worked too, but it changes the output format, the legacy flag handling and the classic history capture that `tests/e2e/build.sh` checks; the one-line change keeps all of that.

### Adapter linger: 30 s to 300 s

Measured on a throwaway daemon after a node build (release `noodled`, `footprint`): the adapter process holds 28 MB physical footprint (34 to 39 MB RSS) while lingering, `noodled` itself 5 to 7 MB. The adapter is its own process, so the 15 MB `noodled` and 20 MB app budgets are unaffected; the 28 MB is paid only while it lingers. The guest builder inside the VM stays up with it (the VM is already running for any build). A restart costs 0.4 to 1.7 s, so 300 s covers an edit-build loop with a coffee-length gap and costs at most 28 MB for 5 minutes after the last build. A prestart on the first CLI connection was not built: it would start the adapter for every `docker` command (`ps`, `run`), not only builds. A lingering native builder holds the `buildkit` lock, so a classic build used to wait out the whole linger (this was most of the 30 to 65 s per `build-bases` check). A classic build now stops an idle native builder first (`stopIdleNativeBuilder`); with the 300 s linger and no such stop the area took 15 minutes with three timeouts. `build-bases` now takes 172 s for 8 checks (0.6 to 13 s each, was 30 to 65 s each), and `E2E_AREA=build` passes 32 of 32. The bench's idle phase now needs `IDLE_SECONDS=310` to see a restart; it was not rerun (a 35 s pause is below the linger, so the restart cost is simply gone).

## Speedups, ranked

| # | Change | Expected gain | Effort |
|---|---|---|---|
| 1 | Classic: resolve a base that is already in the Noodle store without asking the registry (the native path already has a `preferLocal` base lookup), or send `DOCKER_BUILDKIT=0` builds through the native adapter | 1.7 to 1.9 s down to roughly 0.5 s (3 to 4x) on no-change and edit | Small to medium |
| 2 | BuildKit: make a base pulled by the first build resolve like a `docker pull` base (from the Noodle store, no `load metadata`) | no-change 647 to about 135 ms, edit 672 to about 157 ms (4 to 5x) for users who never run `docker pull` | Medium |
| 3 | Longer adapter linger or a start when the CLI first connects (a `docker` command or ping) so it is up by the time `build` arrives | removes 0.4 to 1.7 s after a pause; costs idle memory for as long as the adapter stays up, so check against the 15 MB daemon and 20 MB app budgets | Small (linger) to medium (prestart) |
| 4 | Classic: keep a builder session warm between builds instead of starting one per build | about 0.3 s per build | Medium |
| 5 | Classic image load: skip tar round trip, reuse blobs already in the store as the native path does (`reusableBlobs`) | about 0.1 to 0.2 s per build | Medium |

Cold builds are bound by the `RUN` command, so an engine change does not help them. Cache mounts or a registry or package mirror inside the guest would, and neither is in this list.

## Raw numbers

| Bases | Mode | Fixture | Scenario | p50 ms | min | max | n |
|---|---|---|---|---|---|---|---|
| - | buildkit | - | docker-version | 14 | 14 | 14 | 1 |
| - | classic | node-app | empty | 18359 | 18359 | 18359 | 1 |
| build-pulled | buildkit | node-app | cold | 1562 | 1521 | 1598 | 5 |
| build-pulled | buildkit | node-app | edit | 672 | 664 | 692 | 5 |
| build-pulled | buildkit | node-app | empty | 22555 | 22555 | 22555 | 1 |
| build-pulled | buildkit | node-app | nochange | 647 | 632 | 666 | 5 |
| build-pulled | buildkit | node-app | nochange-after-idle | 2382 | 2005 | 2606 | 3 |
| build-pulled | buildkit | python-app | cold | 3901 | 3710 | 3986 | 5 |
| build-pulled | buildkit | python-app | edit | 561 | 558 | 571 | 5 |
| build-pulled | buildkit | python-app | nochange | 539 | 529 | 558 | 5 |
| build-pulled | classic | node-app | cold | 2803 | 2738 | 2819 | 5 |
| build-pulled | classic | node-app | edit | 1901 | 1821 | 1905 | 5 |
| build-pulled | classic | node-app | nochange | 1896 | 1878 | 1947 | 5 |
| build-pulled | classic | python-app | cold | 5051 | 4545 | 5312 | 5 |
| build-pulled | classic | python-app | edit | 1730 | 1701 | 1744 | 5 |
| build-pulled | classic | python-app | nochange | 1706 | 1688 | 1746 | 5 |
| store-pulled | buildkit | node-app | cold | 1037 | 1013 | 1114 | 5 |
| store-pulled | buildkit | node-app | edit | 157 | 151 | 165 | 5 |
| store-pulled | buildkit | node-app | nochange | 135 | 128 | 138 | 5 |
| store-pulled | buildkit | node-app | nochange-after-idle | 579 | 311 | 725 | 3 |
| store-pulled | buildkit | python-app | cold | 3487 | 3457 | 3618 | 5 |
| store-pulled | buildkit | python-app | edit | 160 | 157 | 209 | 5 |
| store-pulled | buildkit | python-app | nochange | 153 | 146 | 165 | 5 |
| store-pulled | classic | node-app | cold | 2793 | 2770 | 2880 | 5 |
| store-pulled | classic | node-app | edit | 1901 | 1856 | 1915 | 5 |
| store-pulled | classic | node-app | nochange | 1844 | 1821 | 1908 | 5 |
| store-pulled | classic | python-app | cold | 5112 | 5033 | 5153 | 5 |
| store-pulled | classic | python-app | edit | 1716 | 1619 | 1755 | 5 |
| store-pulled | classic | python-app | nochange | 1704 | 1681 | 1745 | 5 |

Reproduce: `build-queue --solo bash bench/builds.sh` (env: `NOODLED`, `NOODLE_RESOURCES`, `DOCKER_BIN`, `DOCKER_PLUGINS`, `RUNS`, `BUILDS_OUT`, `PHASES`). The full run takes about 25 minutes. Earlier exploratory runs on the same machine agree: store-pulled python no-change 223 ms and edit 278 ms, classic no-change 1.7 to 1.8 s.

## Not measured

- A same-machine run of any other engine, so no comparison is made here.
- Anything finer than the build log's step times (no engine instrumentation was added).
- The empty start was a single run per mode; its 4 s gap between classic and BuildKit is one sample, not a result.
