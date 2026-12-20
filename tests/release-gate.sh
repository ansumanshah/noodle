#!/usr/bin/env bash
# release-gate.sh step selection, VM skip and exit status, with every step stubbed: no build, no VM.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/noodle-release-gate.XXXXXX")
trap 'rm -rf "$work"' EXIT
pass=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
fail() { echo "FAIL $1" >&2; sed 's/^/  | /' "$work/out" >&2; exit 1; }

tree=$work/tree stub=$work/bin
mkdir -p "$tree/scripts" "$stub"
cp "${GATE_SCRIPT:-$root/scripts/release-gate.sh}" "$tree/scripts/release-gate.sh"
# STUB_FAIL names the one `just` recipe that fails. Every recipe that ran is logged.
cat >"$stub/build-queue" <<'SH'
#!/bin/sh
[ "$1" = --solo ] && shift
echo "$*" >>ran
case "$*" in *GATE_VM_POOL=1*) exec "$@" ;; esac
[ "$1 $2" = "just ${STUB_FAIL:-none}" ] && exit 1
exit 0
SH
printf '#!/bin/sh\n[ "$1" = --list ] && printf "kube 1\nnet 3\nweb 1\n"\n[ "$1" = --plan ] && echo area\nexit 0\n' >"$tree/scripts/e2e-group.sh"
printf '#!/bin/sh\nexit 0\n' | tee "$tree/scripts/vm-step.sh" "$tree/scripts/build-kernel.sh" >/dev/null
chmod +x "$stub/build-queue" "$tree"/scripts/*.sh
echo one >"$tree/engine.swift"; mkdir "$tree/docs"; printf 'build\nran\n' >"$tree/.gitignore"
git -C "$tree" init -q; git -C "$tree" add -A

run() { # expected-exit
  local want=$1 got=0
  NOODLE_VM_LOCK=$work/lock PATH="$stub:$PATH" bash "$tree/scripts/release-gate.sh" >"$work/out" 2>&1 || got=$?
  [[ $got == "$want" ]] || { echo "exit $got, want $want" >>"$work/out"; return 1; }
}

STEPS=vm run 0 || fail "STEPS=vm passes when every vm step passes"
grep -q '== vm-e2e-kube exit 0' "$work/out" && grep -q '== vm-web exit 0\|== vm-e2e-web exit 0' "$work/out" && grep -q '== vm-machines exit 0' "$work/out" && ! grep -q '== unit' "$work/out" \
  || fail "STEPS=vm runs every vm-* step and nothing else"
ok "STEPS=vm runs every vm-* step and nothing else"
STEPS="unit bench" run 0 && grep -q '== bench exit 0' "$work/out" && ! grep -q '== vm-' "$work/out" || fail "exact step names still select"
ok "exact step names still select"

: >"$tree/ran"; echo note >"$tree/docs/note.txt"
STEPS="unit bench" run 0 && grep -q '== unit already passed' "$work/out" && [[ ! -s $tree/ran ]] || fail "a passed step is not run again"
ok "a passed step is not run again, also after a docs change"
GATE_FRESH=1 STEPS=unit run 0 && grep -q '== unit exit 0' "$work/out" || fail "GATE_FRESH=1 runs it again"
ok "GATE_FRESH=1 runs it again"
echo two >"$tree/engine.swift"
STEPS=unit STUB_FAIL=test-unit run 1 && grep -q 'FAILED' "$work/out" || fail "a changed file runs the step again, and its failure fails the gate"
ok "a changed file runs the step again, and its failure fails the gate"
STEPS=unit run 0 && grep -q '== unit exit 0' "$work/out" || fail "a failed step is not remembered as passed"
ok "a failed step is not remembered as passed"
echo new >"$tree/new.swift"
STEPS=unit run 0 && grep -q '== unit exit 0' "$work/out" || fail "a new untracked file counts as a change"
ok "a new untracked file counts as a change"
STEPS=vm STUB_FAIL=daemon run 1 && ! grep -q '== vm-e2e-kube start' "$work/out" || fail "VM steps are skipped after vm-build fails"
ok "VM steps are skipped after vm-build fails"
echo "release-gate: $pass passed"
