#!/usr/bin/env bash
# App tests in six processes at once. Render tests poll on the main thread, so one process runs them one
# after another; six processes give six main threads. Shards are balanced by measured render time.
set -euo pipefail
cd "$(dirname "$0")/.."
export NOODLE_NO_ACTIVATE=1
swift build --package-path app --build-tests --force-resolved-versions

all='RenderTests|DesignSystemRenderTests|WindowSizeRenderTests'
shards=(
    'shellRendersEveryRoute\('
    'shellRendersEveryRouteAtMinimumSize'
    'shellRendersEveryRouteDark'
    'pageIsNotBlank'
    'PageRenderTests/(?!shellRenders|pageIsNotBlank)|WindowSizeRenderTests|DesignSystemRenderTests|ModelLibraryRenderTests|ModelToolRenderTests'
)
# --ignore-lock: SwiftPM locks .build per command, which would run the shards one at a time. They only read it.
run() { swift test --package-path app --skip-build --ignore-lock "$@"; }
logs=$(mktemp -d)
pids=()
for i in "${!shards[@]}"; do
    run --filter "${shards[$i]}" >"$logs/$i.log" 2>&1 & pids+=($!)
done
run --skip "$all" >"$logs/rest.log" 2>&1 & pids+=($!)

status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
for log in "$logs"/*.log; do
    # Failures in full, then each shard's one-line summary.
    grep -E '✘|error:' "$log" || true
    grep -E 'Test run with|No matching test' "$log" || { echo "no summary in $log"; status=1; }
done
[ "$status" = 0 ] && rm -rf "$logs" || echo "logs kept in $logs"
exit "$status"
