#!/usr/bin/env bash
# release-gate.sh step selection, VM skip and exit status, with every step stubbed: no build, no VM.
set -euo pipefail
# The real gate runs this fixture through test-unit. Only the fixture sets its gate options.
unset GATE_FRESH GATE_PERF GATE_SELECT GATE_PATHS GATE_DRY GATE_VM_POOL GATE_VMS GATE_ACCEPT_WAKE_MISS STEPS E2E_SELECT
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

mkdir -p "$tree/app/Resources"
printf '<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>2.0.0</string></dict></plist>\n' >"$tree/app/Resources/Info.plist"
for accepted in '' 1.0.0 2.0.0; do
  : >"$tree/ran"; want=1; [[ $accepted == 2.0.0 ]] && want=0
  GATE_ACCEPT_WAKE_MISS=$accepted GATE_FRESH=1 STEPS=wake run 0 && grep -q "WAKE_ENFORCE=$want " "$tree/ran" || fail "accepting a wake miss for '$accepted'"
done
ok "a wake miss is accepted only for the version it names"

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
# Each check below must invalidate a previous pass, even if nothing else changed.
mkdir -p "$tree/Sources/NoodleAgent"
STEPS=app run 0 || fail "initial app pass"
echo changed >"$tree/Sources/NoodleAgent/Agent.swift"
STEPS=app run 0 && grep -q '== app exit 0' "$work/out" || fail "agent changes must rerun app tests"
ok "agent changes rerun app tests"

STEPS=unit run 0 || fail "initial unit pass"
GATE_FRESH=1 STEPS=unit STUB_FAIL=test-unit run 1 || fail "a fresh failure is reported"
STEPS=unit run 0 && grep -q '== unit exit 0' "$work/out" || fail "a fresh failure must invalidate the old pass"
ok "a fresh failure invalidates the old pass"

printf '#!/bin/sh\necho area\n' >"$tree/scripts/e2e-select.sh"
chmod +x "$tree/scripts/e2e-select.sh"
GATE_SELECT=1 GATE_PATHS=sample STEPS=vm-e2e-kube run 0 || fail "selected E2E run"
STEPS=vm-e2e-kube run 0 && grep -q '== vm-e2e-kube exit 0' "$work/out" || fail "a subset must not count as the full E2E group"
ok "a partial E2E pass cannot satisfy a full run"
# A large group must respect the scheduler's cap in the plan and in the command.
mkdir -p "$tree/tests"
cp "$root/scripts/e2e-group.sh" "$tree/scripts/e2e-group.sh"
echo "sample 4 18400 networking" >"$tree/tests/e2e-groups.txt"
printf '#!/bin/sh\necho /tmp\n' >"$stub/swift"
printf '#!/bin/sh\necho "$E2E_JOBS"\n' >"$tree/tests/e2e.sh"
chmod +x "$stub/swift" "$tree/tests/e2e.sh"
[[ $(GATE_VMS=2 "$tree/scripts/e2e-group.sh" --list) == "sample 2" ]] || fail "group cost exceeds VM budget"
[[ $(GATE_VMS=2 PATH="$stub:$PATH" "$tree/scripts/e2e-group.sh" sample) == 2 ]] || fail "group launches too many VMs"
[[ $("$tree/scripts/e2e-group.sh" --list) == "sample 4" ]] || fail "default group size changed"
ok "the VM budget caps both advertised and launched workers"

# A step that passes with checks skipped says which, also when a later run reuses the pass.
printf '#!/bin/sh\nprintf "SKIP one-check\\n  | why\\nPASS other\\nSKIP two-check\\n"\n' >"$tree/tests/e2e.sh"
for again in first reused; do
  STEPS=vm-e2e-sample run 0 && grep -qx '== vm-e2e-sample skipped 2: one-check two-check ' "$work/out" || fail "$again run hides skipped checks"
done
grep -q '== vm-e2e-sample already passed' "$work/out" || fail "the second run was meant to reuse the pass"
ok "the summary counts and names skipped checks"
# The real e2e.sh, stopped before it starts a daemon.
got=0; NOODLE_E2E_EXTERNAL=1 NOODLE_VM_LOCK_HELD=1 bash "$root/tests/e2e.sh" no-such-check >"$work/out" 2>&1 || got=$?
[[ $got == 2 ]] && grep -q 'no check matches: no-such-check' "$work/out" || fail "a filter that matches nothing must fail"
ok "an e2e filter that matches no check fails"

# A stale kernel without Apple's container tool: the saved one is used, and a missing one stops the build with its reason.
cat >"$tree/scripts/build-kernel.sh" <<'SH'
#!/bin/sh
[ "${1:-}" = --check ] && exec test -f build/kernel-ready
[ -f build/saved-kernel ] || { echo "no saved kernel"; exit 1; }
touch build/kernel-ready
SH
bare() { NOODLE_VM_LOCK=$work/lock PATH="$stub:/usr/bin:/bin" GATE_FRESH=1 STEPS=vm-build bash "$tree/scripts/release-gate.sh" >"$work/out" 2>&1; }
: >"$tree/ran"; bare && fail "a missing kernel must fail the build"
grep -qx 'no saved kernel' "$tree/build/gate/vm-build.log" && [[ ! -s $tree/ran ]] || fail "a missing kernel must say why and build nothing"
touch "$tree/build/saved-kernel"; bare || fail "a saved kernel must be used"
grep -qx 'just daemon machine tools' "$tree/ran" || fail "the build goes on with the saved kernel"
# With the container tool installed the saved kernel still comes first, and its service is left alone.
rm "$tree/build/kernel-ready"; printf '#!/bin/sh\necho "$@" >>"%s"\nexit 1\n' "$work/container-calls" >"$stub/container"; chmod +x "$stub/container"
bare || fail "a saved kernel must be used when the container tool is installed"
[[ ! -e $work/container-calls ]] || fail "a saved kernel must not start the container service"
rm "$stub/container"
ok "a changed kernel comes from the saved ones first"

# Stop the model fixture before it can install anything.
mkdir "$work/vault"
printf '#!/bin/sh\necho "$NOODLE_HOME" > "$PROBE"\nexit 1\n' >"$stub/noodle"
chmod +x "$stub/noodle"
PROBE="$work/location" E2E_HOME_ROOT="$work/vault" NOODLE_BIN="$stub/noodle" bash "$root/tests/models.sh" >/dev/null 2>&1 && fail "model test ignored a CLI failure"
[[ $(cat "$work/location") == "$work/vault/"* ]] || fail "model fixture ignored E2E_HOME_ROOT"
ok "the model test honors the selected volume"
echo "release-gate: $pass passed"
