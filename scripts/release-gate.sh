#!/usr/bin/env bash
# shellcheck disable=SC2329 # functions run through par and step
# The pre-release pass in four stages. One summary, one log per step in build/gate/. A failed stage stops the gate.
#   0  source checks in parallel, seconds, no build-queue
#   1  vm-build (kernel when its key changed, daemon, machine, tools, staged resources) beside app (its own app/.build). Then models and unit, each alone: one needs the memory, the other misses deadlines when busy
#   2  the tool checks and the VM suites (e2e groups, machines) all at once, holding every build-queue slot and the VM lock.
#      GATE_VMS (default 6) caps the VMs that run together; a suite starts when its VMs fit. Tool checks mostly wait
#   3  perf, alone under build-queue --solo: memory, wake, bench (fewer repeats than a published run; e2e covers its correctness rows). GATE_PERF=0 skips it; a release keeps the default 1.
# Stage 0 always runs. After it, a step that passed is not run again while the files it depends on are the same, so a stopped or failed gate carries on
# where it was. Passes are in build/gate/passed/; GATE_FRESH=1 ignores them.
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
[[ $dry == 1 || ${GATE_VM_POOL:-0} == 1 ]] || : >"$summary"
trap 'trap - INT TERM; kill 0' INT TERM
want() {
  [ -z "${STEPS:-}" ] && return 0
  local w; for w in $STEPS; do [[ $1 == "$w" || $1 == "$w"-* ]] && return 0; done; return 1
}
note() { if [[ $dry == 1 ]]; then echo "$*"; else echo "$*" >>"$summary"; fi; }
# What a step depends on: the working tree less the folders it never reads, its own command, and the macOS build.
inputs() { # name command...
  # The manifest only lists the hashes of other files; with it every step would depend on every file.
  local skip=(':!docs' ':!website' ':!*.md' ':!SOURCE-MANIFEST.sha256')
  case $1 in
    vm-* | memory | wake | bench) skip+=(':!app' ':!tests/NoodleCoreTests' ':!tests/NoodleEngineTests') ;;
    app) skip+=(':!guest' ':!tests' ':!bench' ':!tools' ':!Sources/NoodleEngine' ':!Sources/NoodleAPI' ':!Sources/NoodleDaemon'
                ':!Sources/NoodleVM' ':!Sources/NoodleImages' ':!Sources/NoodleCLI' ':!Sources/NoodleMachine') ;;
    unit) skip+=(':!app' ':!bench') ;;
    models | runners | cli-status | names-host) skip+=(':!app' ':!bench' ':!guest' ':!tests/e2e' ':!tests/NoodleCoreTests' ':!tests/NoodleEngineTests') ;;
    update | tools | setup | first-command-start) skip=(':!website') ;; # these read the notices and the install docs
  esac
  { echo "$*"; sw_vers -buildVersion
    case $1 in vm-e2e-*) printf 'areas=%s\n' "$E2E_SELECT" ;; esac
    git ls-files -s -- . "${skip[@]}"; git diff -- . "${skip[@]}"
    git ls-files -o --exclude-standard -z -- . "${skip[@]}" | xargs -0 shasum 2>/dev/null; } | shasum | cut -c1-40
}
skipped() { # step: how many checks its log says did not run, and which. A step can pass with every check skipped.
  local names; names=$(sed -n 's/^SKIP //p' "$out/$1.log" 2>/dev/null)
  [ -z "$names" ] || echo "== $1 skipped $(grep -c . <<<"$names"): $(tr '\n' ' ' <<<"$names")" >>"$summary"
}
step() { # name command...; exit code of the command, 0 when STEPS leaves the step out
  local n=$1 rc key; shift
  want "$n" || return 0
  if [[ $dry == 1 ]]; then echo "  $n: $(tr -s '\n ' ' ' <<<"$*" | cut -c1-110)"; return 0; fi
  key=$(inputs "$n" "$@")
  # Always run: vm-build is incremental, and the source checks take seconds and read the docs, notices and website
  # that `inputs` leaves out, so an old pass would hide a changed notice or a secret in a doc.
  local always=" vm-build cli-docs notices release-source source-preview groups hub-cache release-publish lint "
  if [[ $always != *" $n "* && ${GATE_FRESH:-0} != 1 && $(cat "$out/passed/$n" 2>/dev/null) == "$key" ]]; then
    echo "== $n already passed $(date -r "$out/passed/$n" '+%F %T') on the same files" >>"$summary"; skipped "$n"; return 0
  fi
  rm -f "$out/passed/$n" || return 1
  echo "== $n start $(date +%T)" >>"$summary"
  "$@" >"$out/$n.log" 2>&1; rc=$?
  echo "== $n exit $rc $(date +%T)" >>"$summary"
  skipped "$n"
  # An edit during the run leaves no record: what passed is not what is there now.
  if [[ $rc == 0 && $(inputs "$n" "$@") == "$key" ]]; then mkdir -p "$out/passed"; echo "$key" >"$out/passed/$n"; fi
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
tool_check() { local b; b=$(bin); NOODLE_BIN="$b/noodle" NOODLED_BIN="$b/noodled" DOCKER_BIN="${DOCKER_BIN:-build/tools/docker}" bash "tests/$1.sh"; }
cli_docs() { python3 scripts/gen-cli-docs.py --check "$(bin)/noodle"; }
# The kernel builds in Apple's container service; start it only for the build when it was not running.
# The compile runs inside the container service's VM, so build-queue sees no CPU in its tree: no stall or hold cap.
kernel() { local was=0 rc; container system status >/dev/null 2>&1 && was=1
  [[ $was == 1 ]] || container system start --enable-kernel-install || return
  scripts/build-kernel.sh; rc=$?
  [[ $was == 1 ]] || container system stop; return "$rc"; }
vm_build() {
  # A saved kernel first: with Apple's container tool hidden, build-kernel.sh copies one or stops. Without the tool that is final.
  if ! scripts/build-kernel.sh --check && ! PATH=/usr/bin:/bin:/usr/sbin:/sbin scripts/build-kernel.sh && ! command -v container >/dev/null; then return 1; fi
  if ! scripts/build-kernel.sh --check; then echo "kernel key changed: rebuilding build/kernel/vmlinux"; BUILD_QUEUE_STALL=0 BUILD_QUEUE_MAX_HOLD=0 solo bash -c "$(declare -f kernel); kernel" || return; fi
  slot just daemon machine tools
}
vm_chain() {
  [[ $dry == 1 ]] && want vm-build && echo "  kernel: $(scripts/build-kernel.sh --check && echo 'key matches, no rebuild' || echo 'key changed, rebuilt alone before vm-build')"
  step vm-build vm_build || return
  step cli-docs cli_docs
}

if [[ ${GATE_VM_POOL:-0} != 1 ]]; then # the child that runs the VM suites starts at stage 2
note "== stage 0: source checks, in parallel"
par step notices bash scripts/gen-notice.sh --check
par step release-source app/tests/release-source.sh # export contracts and the gitleaks secret scan
par step source-preview bash tests/source-preview.sh
par step groups bash -c 'scripts/e2e-group.sh --check && scripts/e2e-select.sh --check'
par step hub-cache scripts/hub-cache.py --self-test
par step release-publish bash tests/release-publish.sh # stubs: an unsigned or unnotarized build cannot be published
par step lint bash -c 'shellcheck --severity=error scripts/*.sh scripts/mkinitramfs tests/*.sh tests/e2e/*.sh'
joined || { note "== stage 0 failed: later stages skipped"; finish 1; }

note "== stage 1: builds, then unit and models, each alone"
par vm_chain
par step app slot just test-app
joined || { note "== stage 1 failed: later stages skipped"; finish 1; }
# Alone on the Mac: it loads a 3.3 GB model, and beside other builds the memory guard unloads it mid-test.
# E2E_KEEP keeps its runner.log when it fails.
models() { solo env E2E_KEEP=1 NOODLE_BIN="$(bin)/noodle" bash tests/models.sh; }
step models models || { note "== stage 1 failed: later stages skipped"; finish 1; }
step unit solo just test-unit || { note "== stage 1 failed: later stages skipped"; finish 1; }

note "== stage 2: tool checks beside the VM suites"
for t in update tools setup first-command-start runners cli-status names-host; do par step "$t" tool_check "$t"; done
fi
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
# Runs in a child that holds the slots and the VM lock (GATE_VM_POOL=1), see the top of stage 2.
vm_pool() {
  local vms=${GATE_VMS:-6} used=0 rc=0 job name cost stamp k; stamp=$(date +%Y%m%d-%H%M%S)
  local -a run=() next=() jobs=()
  while read -r name cost; do
    want "vm-e2e-$name" || continue
    if [ -z "$(scripts/e2e-group.sh --plan "$name")" ]; then note "  vm-e2e-$name: skipped, no selected areas"; continue; fi
    jobs+=("vm-e2e-$name $cost")
  done < <(scripts/e2e-group.sh --list)
  # Own daemon and VM each: crash recovery, the legacy disk upgrade, a killed build supervisor, and what automatic cleanup may delete.
  for name in machines recovery migrate-disk disk-repair supervisor-kill disk-reclaim image-autoprune; do want "vm-$name" && jobs+=("vm-$name 1"); done
  export E2E_RESULTS_STAMP=$stamp
  for job in ${jobs[@]+"${jobs[@]}"}; do
    read -r name cost <<<"$job"
    if [[ $dry == 1 ]]; then echo "  $name: $cost VM(s)"; continue; fi
    while ((used > 0 && used + cost > vms)); do
      sleep 0.5; next=()
      for k in "${run[@]}"; do # "pid cost"
        if kill -0 "${k% *}" 2>/dev/null; then next+=("$k"); else wait "${k% *}" || rc=1; used=$((used - ${k#* })); fi
      done
      run=(${next[@]+"${next[@]}"})
    done
    case $name in
      vm-e2e-*) step "$name" scripts/e2e-group.sh "${name#vm-e2e-}" & ;;
      *) step "$name" scripts/vm-step.sh "tests/${name#vm-}.sh" & ;;
    esac
    run+=("$! $cost"); used=$((used + cost))
  done
  for k in ${run[@]+"${run[@]}"}; do wait "${k% *}" || rc=1; done
  # One result file for `just e2e-failed` and for the next run's split.
  if compgen -G "build/e2e/results-$stamp-*.tsv" >/dev/null; then
    cat "build/e2e/results-$stamp-"*.tsv >"build/e2e/results-$stamp.tsv"; ln -sfn "results-$stamp.tsv" build/e2e/results-latest.tsv
  fi
  return "$rc"
}
failed=0
if [[ $dry == 1 || ${GATE_VM_POOL:-0} == 1 ]]; then vm_pool || failed=1
elif want vm-machines || want vm-e2e-any || [[ " ${STEPS:-}" == *" vm-"* ]]; then
  # The VM lock first, then build-queue, like the CI jobs: the other order lets the two wait for each other.
  BUILD_QUEUE_STALL=0 BUILD_QUEUE_SOLO_MAX_HOLD=3600 /usr/bin/lockf -k "${NOODLE_VM_LOCK:-/tmp/noodle-vm.lock}" \
    env NOODLE_VM_LOCK_HELD=1 bash -c "$(declare -f solo); solo env GATE_VM_POOL=1 \"\$0\"" "$0" || failed=1
fi
[[ ${GATE_VM_POOL:-0} == 1 ]] && exit "$failed"
joined || failed=1
[[ $failed == 0 ]] || { note "== stage 2 failed: perf skipped"; finish 1; }

if [[ ${GATE_PERF:-1} == 1 ]]; then
  note "== stage 3: perf, alone"
  step memory solo just memory || failed=1
  # GATE_ACCEPT_WAKE_MISS=<version>: the release owner accepts a wake over 150 ms for that version only. It is still measured.
  enforce=1
  if [[ -n ${GATE_ACCEPT_WAKE_MISS:-} && $GATE_ACCEPT_WAKE_MISS == "$(plutil -extract CFBundleShortVersionString raw app/Resources/Info.plist 2>/dev/null)" ]]; then
    enforce=0; note "== wake: a miss of the 150 ms target is accepted for $GATE_ACCEPT_WAKE_MISS"
  fi
  step wake   solo env WAKE_OUTPUT="$out/wake.json" WAKE_ENFORCE="$enforce" bash tests/wake.sh || failed=1
  step bench  solo env BENCH_IDLE_SLEEP=10 just bench --io-runs 3 --devloop-runs 3 --idle-seconds 10 --wake-wait 20 \
    --suite lifecycle,api,storage,network,watch,compose,devloop,resources || failed=1
fi
finish "$failed"
