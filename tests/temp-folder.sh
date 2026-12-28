#!/usr/bin/env bash
# scripts/with-temp-folder.sh leaves nothing behind, whether the command ends, fails or is stopped. Takes a few seconds.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "temp-folder: $*" >&2; exit 1; }

scripts/with-temp-folder.sh sh -c 'echo "$TMPDIR" >"$1"; mkdir "$TMPDIR/locked"; touch "$TMPDIR/locked/x"; chmod 500 "$TMPDIR/locked"' - "$work/folder"
[ -s "$work/folder" ] || fail "the command got no folder"
[ ! -e "$(cat "$work/folder")" ] || fail "the folder is still there after the command ended"

code=0; scripts/with-temp-folder.sh sh -c 'exit 7' || code=$?
[ "$code" = 7 ] || fail "exit code $code instead of 7"

for signal in INT TERM HUP; do
  rm -f "$work/folder" "$work/child"
  # A program started by the command keeps writing, as a compiler does under `swift build`.
  # bash starts background commands deaf to INT, and a deaf shell cannot listen again, so Python turns it back on.
  python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
    scripts/with-temp-folder.sh sh -c 'sh -c "echo \$\$ >\"$2\"; while :; do date >\"\$TMPDIR/more\"; sleep 0.05; done" & echo "$TMPDIR" >"$1"; wait' - "$work/folder" "$work/child" &
  runner=$!
  for _ in {1..100}; do [ -s "$work/folder" ] && [ -s "$work/child" ] && break; sleep 0.05; done
  folder=$(cat "$work/folder"); [ -d "$folder" ] || fail "no folder while running"
  kill "-$signal" "$runner"
  for _ in {1..100}; do kill -0 "$runner" 2>/dev/null || break; sleep 0.1; done
  ! kill -0 "$runner" 2>/dev/null || fail "still running after $signal"
  code=0; wait "$runner" || code=$?
  [ "$code" -gt 128 ] || fail "$signal ended with $code"
  [ ! -e "$folder" ] || fail "the folder is still there after $signal"
  ! kill -0 "$(cat "$work/child")" 2>/dev/null || fail "a program is still running after $signal"
done
echo "temp-folder: ok"
