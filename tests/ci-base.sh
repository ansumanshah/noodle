#!/usr/bin/env bash
# What a push is compared with in CI (scripts/ci-base.sh), with gh stubbed: no network.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/noodle-ci-base.XXXXXX")
trap 'rm -rf "$work"' EXIT
pass=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
fail() { echo "FAIL $1" >&2; exit 1; }

tree=$work/tree stub=$work/bin
mkdir -p "$tree/scripts" "$tree/Sources" "$stub"
cp "$root/scripts/ci-base.sh" "$root/scripts/ci-changes.sh" "$root/scripts/e2e-select.sh" "$tree/scripts/"
# STUB_RUNS holds the head commits of the successful runs, newest first. STUB_FAIL=1 is a failed lookup.
cat >"$stub/gh" <<'SH'
#!/bin/sh
[ "${STUB_FAIL:-0}" = 1 ] && exit 1
case "$*" in *"--workflow ci.yml --branch main --event push --status success"*) ;; *) exit 2 ;; esac
for sha in $STUB_RUNS; do echo "$sha"; done
SH
chmod +x "$stub/gh"
g() { git -C "$tree" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
commit() { echo "$1" >>"$tree/$1"; g add -A; g commit -qm "$1"; g rev-parse HEAD; }
g init -q
green=$(commit Sources/a.swift)
broken=$(commit Sources/b.swift)
head=$(commit CHANGELOG.md)
other=$(g commit-tree -m other "$(g rev-parse 'HEAD^{tree}')")

base() { (cd "$tree" && PATH="$stub:$PATH" bash scripts/ci-base.sh main 2>/dev/null); }

[[ $(STUB_RUNS="$green" base) == "sha=$green" ]] || fail "the last successful run is the base"
jobs=$(cd "$tree" && bash scripts/ci-changes.sh "$green")
grep -qx engine=true <<<"$jobs" && grep -qx app=true <<<"$jobs" && grep -qx e2e=true <<<"$jobs" \
  || fail "a docs push after a broken push still checks the broken one"
ok "a docs-only push after a broken one still checks the broken change"
[[ $(STUB_RUNS="$other $head $green" base) == "sha=$green" ]] || fail "runs outside this history and of HEAD are passed over"
ok "runs outside this history, and of this same commit, are passed over"
[[ $(STUB_RUNS="$broken $green" base) == "sha=$broken" ]] || fail "the newest successful run wins"
ok "the newest successful run wins"
for case in "STUB_RUNS=" "STUB_RUNS=$other" "STUB_FAIL=1"; do
  [[ $(export "$case"; base) == "sha=" ]] || fail "$case must give no base"
done
jobs=$(cd "$tree" && bash scripts/ci-changes.sh "")
[[ $jobs == $'engine=true\napp=true\ne2e=true' ]] || fail "no base runs every job"
ok "no successful run, or a failed lookup, runs everything"
echo "ci-base: $pass passed"
