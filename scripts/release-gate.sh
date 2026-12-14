#!/usr/bin/env bash
# shellcheck disable=SC2329 # functions run through par and step
# The pre-release pass in four stages. One summary, one log per step in build/gate/. A failed stage stops the gate.
#   0  source checks in parallel, seconds, no build-queue
#   1a vm-build (kernel when its key changed, daemon, machine, tools, staged resources), then tools and dist, beside
#      app (its own app/.build), in build-queue slots
#   1b engine-alone, after 1a: it links build/resources, which vm-build rewrites
#   1c unit, last and alone: its disk tests run build/resources/mke2fs, and its timing tests miss deadlines when busy
#   2  VM suites one after another: e2e groups (each shards itself), machines, setup. Each takes the VM lock itself.
#   3  perf, alone under build-queue --solo: memory, wake, bench. GATE_PERF=0 skips it; a release keeps the default 1.
# STEPS="vm bench" re-runs steps: a word matches a step name or its prefix (vm = every vm-* step).
# GATE_SELECT=1 runs only the e2e areas scripts/e2e-select.sh picks for the change since GATE_BASE (default: the
# merge base with main), working tree included. A release runs every area. GATE_PATHS="a b" selects for those
# repo paths instead of git, to try the selection on a sample diff.
# GATE_DRY=1 prints the plan, with the selected e2e areas, and runs nothing. Exits non-zero when any step failed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit
export BUILD_QUEUE_TIMEOUT="${BUILD_QUEUE_TIMEOUT:-7200}"
out=build/gate; mkdir -p "$out"; summary=$out/summary.txt
dry=${GATE_DRY:-0}
[[ $dry == 1 ]] || : >"$summary"
trap 'trap - INT TERM; kill 0' INT TERM
want() {
  [ -z "${STEPS:-}" ] && return 0
  local w; for w in $STEPS; do [[ $1 == "$w" || $1 == "$w"-* ]] && return 0; done; return 1
}
note() { if [[ $dry == 1 ]]; then echo "$*"; else echo "$*" >>"$summary"; fi; }
step() { # name command...; exit code of the command, 0 when STEPS leaves the step out
  local n=$1 rc; shift
  want "$n" || return 0
  if [[ $dry == 1 ]]; then echo "  $n: $(tr -s '\n ' ' ' <<<"$*" | cut -c1-110)"; return 0; fi
  echo "== $n start $(date +%T)" >>"$summary"
  "$@" >"$out/$n.log" 2>&1; rc=$?
  echo "== $n exit $rc $(date +%T)" >>"$summary"
  return "$rc"
}
pids=()
par() { if [[ $dry == 1 ]]; then "$@"; else "$@" & pids+=($!); fi; }
joined() { local p rc=0; for p in ${pids[@]+"${pids[@]}"}; do wait "$p" || rc=1; done; pids=(); return "$rc"; }
finish() {
  note "== done $(date +%T)$([[ $1 == 1 ]] && echo ' FAILED')"
  [[ $dry == 1 ]] || cat "$summary"
  exit "$1"
}
# build-queue is an optional machine-wide lock; without it steps run directly.
slot() { if command -v build-queue >/dev/null; then build-queue "$@"; else "$@"; fi; }
solo() { if command -v build-queue >/dev/null; then build-queue --solo "$@"; else "$@"; fi; }
bin() { swift build -c release --show-bin-path 2>/dev/null; }
tool_scripts() { local b; b=$(bin); python3 scripts/gen-cli-docs.py --check "$b/noodle" || return 1; for t in runners models cli-status update tools; do NOODLE_BIN="$b/noodle" bash "tests/$t.sh" || return 1; done
  NOODLE_BIN="$b/noodle" NOODLED_BIN="$b/noodled" bash tests/names-host.sh; }
# The kernel builds in Apple's container service; start it only for the build when it was not running.
# The compile runs inside the container service's VM, so build-queue sees no CPU in its tree: no stall or hold cap.
kernel() { local was=0 rc; container system status >/dev/null 2>&1 && was=1
  [[ $was == 1 ]] || container system start --enable-kernel-install || return
  scripts/build-kernel.sh; rc=$?
  [[ $was == 1 ]] || container system stop; return "$rc"; }
vm_build() {
  if ! scripts/build-kernel.sh --check; then echo "kernel key changed: rebuilding build/kernel/vmlinux"; BUILD_QUEUE_STALL=0 BUILD_QUEUE_MAX_HOLD=0 solo bash -c "$(declare -f kernel); kernel" || return; fi
  slot just daemon machine tools
}
vm_chain() {
  [[ $dry == 1 ]] && want vm-build && echo "  kernel: $(scripts/build-kernel.sh --check && echo 'key matches, no rebuild' || echo 'key changed, rebuilt alone before vm-build')"
  step vm-build vm_build || return
  step tools slot bash -c "$(declare -f bin tool_scripts); tool_scripts" || return
  step dist slot just dist-test
}

note "== stage 0: source checks, in parallel"
par step notices bash scripts/gen-notice.sh --check
par step release-source app/tests/release-source.sh # export contracts and the gitleaks secret scan
par step source-preview bash tests/source-preview.sh
par step groups bash -c 'scripts/e2e-group.sh --check && scripts/e2e-select.sh --check'
par step lint bash -c 'shellcheck --severity=error scripts/*.sh scripts/mkinitramfs tests/*.sh tests/e2e/*.sh'
joined || { note "== stage 0 failed: later stages skipped"; finish 1; }

note "== stage 1a: vm-build, tools, dist beside app, in build-queue slots"
par vm_chain
par step app slot just test-app
joined || { note "== stage 1a failed: later stages skipped"; finish 1; }
note "== stage 1b: engine-alone"
step engine-alone slot just engine-alone || { note "== stage 1b failed: later stages skipped"; finish 1; }
note "== stage 1c: unit, alone"
step unit solo just test-unit || { note "== stage 1c failed: VM stages skipped"; finish 1; }

note "== stage 2: VM suites, one after another"
export E2E_INCLUDE_SLOW=1
sel=all
if [[ ${GATE_SELECT:-0} == 1 ]]; then
  if [[ -n ${GATE_PATHS:-} ]]; then sel=$(tr ' ' '\n' <<<"$GATE_PATHS" | scripts/e2e-select.sh --paths) || sel=all
  else sel=$(scripts/e2e-select.sh "${GATE_BASE:-$(git merge-base HEAD main 2>/dev/null)}") || sel=all; fi
  sel=$(tr '\n' ' ' <<<"$sel"); sel=${sel% }
  # A failed or empty selection runs everything; only an explicit `none` skips the e2e groups.
  case $sel in "") sel=all ;; none) sel="" ;; esac
fi
export E2E_SELECT=$sel
note "  e2e areas: ${sel:-none}"
failed=0
for g in $(scripts/e2e-group.sh --list); do
  want "vm-e2e-$g" || continue
  areas=$(scripts/e2e-group.sh --plan "$g")
  if [ -z "$areas" ]; then note "  vm-e2e-$g: skipped, no selected areas"; continue; fi
  [[ $dry == 1 && $sel != all ]] && echo "  vm-e2e-$g areas: $areas"
  step "vm-e2e-$g" scripts/e2e-group.sh "$g" || failed=1
done
step vm-machines scripts/vm-step.sh tests/machines.sh || failed=1
step vm-setup    scripts/vm-step.sh tests/setup.sh || failed=1
[[ $failed == 0 ]] || { note "== stage 2 failed: perf skipped"; finish 1; }

if [[ ${GATE_PERF:-1} == 1 ]]; then
  note "== stage 3: perf, alone"
  step memory solo just memory || failed=1
  step wake   solo env WAKE_OUTPUT="$out/wake.json" WAKE_ENFORCE=1 bash tests/wake.sh || failed=1
  step bench  solo just bench || failed=1
fi
finish "$failed"
