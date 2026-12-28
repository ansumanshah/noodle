#!/usr/bin/env bash
# App tests in six processes at once. Render tests poll on the main thread, so one process runs them one
# after another; six processes give six main threads. Shards are balanced by measured render time.
set -euo pipefail
cd "$(dirname "$0")/.."
export NOODLE_NO_ACTIVATE=1
# Swift Testing starts every test at once, and a test's time limit runs while it waits for the main thread behind all
# the others: a test that does nothing fails that way on a busy Mac. With a few at a time the limit measures the test.
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-8}"
swift build --package-path app --build-tests --force-resolved-versions

shards=(
    'shellRendersEveryRoute\('
    'shellRendersEveryRouteAtMinimumSize'
    'shellRendersEveryRouteDark'
    'pageIsNotBlank'
)
# SwiftPM serializes readers by default. The build has finished before any shard starts.
logs=$(mktemp -d)
run() {
    local name=$1 rc=0
    shift
    local log="$logs/$name.log"
    swift test --package-path app --skip-build --ignore-lock "$@" >"$log" 2>&1 || rc=$?
    grep -E '✘|error:' "$log" || true
    grep 'Test run with' "$log" | sed "s/^/[$name] /" || { echo "no summary in $log"; rc=1; }
    return "$rc"
}
pids=()
for i in "${!shards[@]}"; do
    run "$i" --filter "${shards[$i]}" & pids+=($!)
done
# Include new render suites automatically. Keep the slow cases above in their own processes.
dedicated=$(IFS='|'; echo "${shards[*]}")
run render --filter RenderTests --skip "$dedicated" & pids+=($!)
run rest --skip RenderTests & pids+=($!)

status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
[ "$status" = 0 ] && rm -rf "$logs" || echo "logs kept in $logs"
exit "$status"
