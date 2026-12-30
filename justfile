# Noodle workspace tasks. Engine recipes also run in the standalone release tree.
import "engine.just"

[private]
workspace:
    @just --list

# Assemble and ad-hoc sign build/Noodle.app.
app: resources
    scripts/make-app.sh

# Capture the website's product screens from demo mode (see scripts/capture-site-shots.sh).
site-shots *names: app
    scripts/capture-site-shots.sh {{names}}

# App tests without the render suite (about 15 s in one process): the inner loop for non-visual changes.
test-app-fast:
    SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 NOODLE_NO_ACTIVATE=1 swift test --package-path app --force-resolved-versions --skip PageRenderTests

# Database drivers, policies, imports and screens. Live fixtures still require explicit opt-in.
test-data: test-data-core test-data-app

test-data-core:
    swift test --force-resolved-versions --filter NoodleDataTests

test-data-app:
    SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 NOODLE_NO_ACTIVATE=1 swift test --package-path app --force-resolved-versions --filter 'NoodleAppTests\.(Data|RenderTests/Data|editingATableFilter|showStoppedDatabase)'

# One e2e group from tests/e2e-groups.txt (each under 10 minutes): just e2e-group kube
e2e-group name: daemon tools
    scripts/e2e-group.sh {{name}}

# The pre-release pass in four stages, one summary file (scripts/release-gate.sh): just gate
gate:
    scripts/release-gate.sh

# CI runs exactly these recipes (docs/ci.md). Each one also runs here on a Mac.
# Check the committed tree, including website files and intermediate commits.
ci-release-checks:
    python3 -B bench/test_coding.py
    python3 -B bench/test_daily.py
    python3 -B bench/test_bugfix.py
    python3 -B scripts/privacy.py check
    just test-publishing
    bash scripts/gen-notice.sh --check
    just test-release-source
    just test-source-preview

# Before a public push: the three hosted jobs above and below, run on the exported tree GitHub will build.
ci-rehearse:
    scripts/ci-rehearse.sh

# Engine: stage the pinned e2fsprogs the disk tests run, then Swift, guest and shell checks.
ci-engine:
    scripts/build-mke2fs.sh
    mkdir -p build/resources
    for f in mke2fs e2fsck tune2fs mke2fs.conf; do cp "build/tools/e2fsprogs-1.47.4/$f" "build/resources/$f"; done
    just test-unit

# App: every app test except the render suites, which read rendered text back and need a Noodle runner.
ci-app:
    SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 NOODLE_NO_ACTIVATE=1 swift test --package-path app --force-resolved-versions --skip RenderTests

# App render suites on a Noodle runner: the whole sharded app run, whose non-render shard adds no wall time.
ci-app-render:
    just test-app

# VM end to end on a Noodle runner: build, then the e2e areas the change since base needs (all without a base).
# CI runs the two halves apart (steps="vm-build", then "vm-e2e") so only the build holds the engine cache lock.
ci-e2e base="" steps="vm-build vm-e2e":
    GATE_SELECT={{ if base == "" { "0" } else { "1" } }} GATE_BASE="{{base}}" GATE_PERF=0 STEPS="{{steps}}" scripts/release-gate.sh

# Run app Swift tests, including offscreen render tests, in six processes (under a minute).
# The lockfile decides versions: CI once re-resolved here and failed the notice pins.
test-app:
    scripts/test-app-shards.sh

# Real native MLX serving from a repository-owned scratch container. Downloads on first use.
test-models-mlx-workloads: app tools
    NOODLE_HOME="$PWD/build/models-mlx/inference-home" build/Noodle.app/Contents/Helpers/noodle model pull qwen3-0.6b-mlx
    python3 app/tests/models-mlx-workloads.py

# Exercise kernel-source packaging with fixtures.
test-release-source:
    app/tests/release-source.sh

# Install the development tools and Git checks for this clone.
setup:
    @python3 -c 'import sys; sys.version_info >= (3, 11) or sys.exit("Install Python 3.11 or later and run just setup again.")'
    mise trust mise.toml
    mise install zig go gitleaks shellcheck
    @gitleaks version >/dev/null || { echo "Activate mise in your shell and run just setup again." >&2; exit 1; }
    python3 -B scripts/privacy.py install

# Regenerate the tracked source inventory after staging new or removed paths.
manifest:
    python3 -B scripts/privacy.py manifest

# Offline tests with throwaway Git repositories and fake publishing services.
test-publishing:
    python3 -B -m unittest discover -s tests -p 'test_p*.py'
    bash tests/release-publish.sh

# Preview by default. Only the literal --publish option can submit a release.
publish action="":
    @if [ -z {{quote(action)}} ]; then python3 -B scripts/publish.py; else python3 -B scripts/publish.py {{quote(action)}}; fi

# Local release pipeline: plan, build, dmg, source, feed, verify, notarize.
release step="plan":
    scripts/release.sh {{step}}

# Prepare the complete open-source candidate without history or local settings.
preview-source directory:
    bash scripts/preview-source.sh "{{directory}}"

# Verify the complete source export using a disposable local directory.
test-source-preview:
    bash tests/source-preview.sh

# Static checks via hk (hk.pkl, maintainer checkout only); elsewhere shellcheck at error severity.
check:
    if [ -f hk.pkl ]; then hk check; else shellcheck -S error scripts/*.sh tests/*.sh; fi

# Remove app build output in addition to the engine's clean recipe.
clean-app:
    swift package --package-path app clean || true
    rm -rf app/.build

# Engine benchmark on a throwaway Noodle home at 2 CPUs and 8 GiB. Pass flags: just bench --quick --suite api
bench *flags: daemon tools
    #!/usr/bin/env bash
    set -euo pipefail
    home=$(mktemp -d /tmp/noodle-bench.XXXXXX)
    printf '{"cpus":2,"memory_mib":8192,"idle_sleep_seconds":%s}' "${BENCH_IDLE_SLEEP:-60}" > "$home/vm.json"
    NOODLE_HOME="$home" NOODLE_RESOURCES="$PWD/build/resources" "$(swift build -c {{config}} --show-bin-path)/noodled" > "$home/daemon.log" 2>&1 &
    daemon=$!
    trap 'kill "$daemon" 2>/dev/null || true; wait "$daemon" 2>/dev/null || true; rm -rf "$home"' EXIT
    deadline=$((SECONDS + 15))
    until curl -fs --max-time 1 --unix-socket "$home/run/docker.sock" http://localhost/_ping >/dev/null; do
        if (( SECONDS >= deadline )) || ! kill -0 "$daemon" 2>/dev/null; then
            echo "bench: Docker API did not become ready" >&2
            tail -20 "$home/daemon.log" >&2
            exit 1
        fi
        sleep 0.05
    done
    python3 bench/engine_bench.py run --engine noodle --host "unix://$home/run/docker.sock" --proc noodled {{flags}}
