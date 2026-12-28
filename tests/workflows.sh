#!/usr/bin/env bash
# Exercise the CLI with a stand-in linter. No runner, GitHub or tool downloads.
set -euo pipefail
: "${NOODLE_BIN:?set NOODLE_BIN to the built noodle executable}"
work=$(mktemp -d /tmp/noodle-workflows.XXXXXX)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" NOODLE_HOME="$work/noodle" NOODLE_TOOLS_MIRROR="file://$work"
export PATH="$work/bin:/usr/bin:/bin" NOODLE_NO_LAUNCHCTL=1
mkdir -p "$HOME" "$work/bin" "$work/repo"
touch "$work/repo/--fix.yml" "$work/repo/build app.yaml" "$work/repo/skip.txt"
cat >"$work/bin/arbitre" <<'STUB'
#!/bin/bash
set -eu
[[ -f './--fix.yml' && $# == 4 && $1 == --no-online && $2 == -- && $3 == --fix.yml && $4 == 'build app.yaml' ]] || exit 3
exit 17
STUB
chmod +x "$work/bin/arbitre"
status=0
"$NOODLE_BIN" workflows check "$work/repo" --arbitre || status=$?
[[ $status == 17 && ! -e "$NOODLE_HOME/tools/arbitre" ]] || { echo "FAIL installed Arbitre invocation ($status)" >&2; exit 1; }
echo "ok   workflow checks pass filenames safely and return the installed linter's status"
