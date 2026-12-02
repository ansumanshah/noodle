#!/usr/bin/env bash
# Print a `swift test --skip` regex naming every suite or test tagged `.slow`.
# This toolchain's `swift test` has no tag filter, so the tag stays the source of truth and the names are derived.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
names=$(grep -rl --include='*.swift' '\.tags(\.slow' "$root/tests" | xargs awk '
  /\.tags\(\.slow/ { s = $0; if (s !~ /(struct|func) /) { getline n; s = s " " n }
    if (match(s, /(struct|func) [A-Za-z0-9_]+/)) { m = substr(s, RSTART, RLENGTH); sub(/^(struct|func) /, "", m); print m } }' | sort -u)
# An empty --skip pattern would match, and skip, every test.
[[ -n $names ]] || { echo "slow-tests: no .slow tests found" >&2; exit 1; }
paste -sd'|' - <<<"$names"
