#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: engine. Sourced by tests/e2e.sh; do not run directly.

# ===================================================================== checks: engine
t_engine_api_ping_answers() {
  eq "$(curl -sf --unix-socket "$SOCK" http://localhost/_ping)" OK
  if [ "$EXTERNAL" != 1 ]; then
    local vm; vm=$(curl -sf --unix-socket "$SOCK" http://localhost/noodle/vm/status)
    python3 -c 'import json, sys; s=json.loads(sys.argv[1]); assert not s["guestAgentReady"] or s["vmRunning"]' "$vm"
  fi
}
t_engine_api_version_negotiation_works() {
  nonempty "$(d version -f '{{.Server.Version}}')" server version
  nonempty "$(d version -f '{{.Server.APIVersion}}')" api version
  eq "$(d version -f '{{.Server.Os}}')" linux
}
t_engine_info_reports_arm64_linux() {
  eq "$(d info -f '{{.OSType}}')" linux
  case $(d info -f '{{.Architecture}}') in aarch64|arm64) ;; *) echo "bad arch"; return 1 ;; esac
  nonempty "$(d info -f '{{.NCPU}}')" ncpu
  nonempty "$(d info -f '{{.MemTotal}}')" memtotal
}
t_disk_reclaim_returns_space_to_the_mac() {
  [ "$EXTERNAL" != 1 ] || return 0
  local with after
  d run --name e2e-trim "$IMG" sh -c 'dd if=/dev/urandom of=/fill bs=1M count=200 2>/dev/null; sync'
  sync; with=$(stat -f %b "$NOODLE_HOME/data.img")
  d rm e2e-trim >/dev/null
  curl -sf --max-time 120 --unix-socket "$SOCK" -X POST http://localhost/noodle/disk/reclaim >/dev/null
  after=$(stat -f %b "$NOODLE_HOME/data.img")
  # 512-byte blocks: at least 150 of the 200 MiB must be back on the Mac.
  [ $((with - after)) -ge 307200 ] || { echo "data.img: $with blocks with the file, $after after the reclaim"; return 1; }
}
t_disk_shrinks_after_removing_a_container() {
  [ "$EXTERNAL" != 1 ] || return 0
  local with after
  d run --name e2e-trim2 "$IMG" sh -c 'dd if=/dev/urandom of=/fill bs=1M count=200 2>/dev/null; sync'
  sync; with=$(stat -f %b "$NOODLE_HOME/data.img")
  d rm e2e-trim2 >/dev/null
  sleep 4 # no command: the engine trims 2 s after the last removal
  after=$(stat -f %b "$NOODLE_HOME/data.img")
  [ $((with - after)) -ge 307200 ] || { echo "data.img: $with blocks with the file, $after 4 s after docker rm"; return 1; }
}
# The path `noodle runners cache clear` and `noodle runners clean` take: a plain `docker volume rm`.
t_disk_shrinks_after_removing_a_volume() {
  [ "$EXTERNAL" != 1 ] || return 0
  local with after
  d run --rm -v e2e-trimvol:/v "$IMG" sh -c 'dd if=/dev/urandom of=/v/fill bs=1M count=200 2>/dev/null; sync'
  sync; with=$(stat -f %b "$NOODLE_HOME/data.img")
  d volume rm e2e-trimvol >/dev/null
  sleep 4
  after=$(stat -f %b "$NOODLE_HOME/data.img")
  [ $((with - after)) -ge 307200 ] || { echo "data.img: $with blocks with the volume, $after 4 s after docker volume rm"; return 1; }
}
# People clean up when nothing runs, so the VM sleeps: the space must come back without waiting for the next container.
cleanup_while_asleep() { # cleanup_while_asleep [reclaim]
  [ "$EXTERNAL" != 1 ] || return 0
  local with others
  others=$(d ps -q)
  [ -z "$others" ] || d stop -t 0 $others >/dev/null
  [ -z "$others" ] || trap "d start $(echo $others) >/dev/null 2>&1 || true" EXIT
  sleep_vm() {
    curl -sf --max-time 30 --unix-socket "$SOCK" -X POST http://localhost/noodle/vm/sleep >/dev/null
    curl -sf --max-time 30 --unix-socket "$SOCK" http://localhost/noodle/vm/status | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin)["vmRunning"])'
  }
  # 512-byte blocks: at least 150 of the 200 MiB must be back on the Mac.
  shrunk() { [ $((with - $(stat -f %b "$NOODLE_HOME/data.img"))) -ge 307200 ]; }
  d run --rm -v e2e-asleep:/v "$IMG" sh -c 'dd if=/dev/urandom of=/v/fill bs=1M count=200 2>/dev/null; sync'
  # Blocks earlier checks freed must not count as this one's.
  curl -sf --max-time 120 --unix-socket "$SOCK" -X POST http://localhost/noodle/disk/reclaim >/dev/null
  wait_for 30 sleep_vm
  sync; with=$(stat -f %b "$NOODLE_HOME/data.img")
  d volume rm e2e-asleep >/dev/null
  if [ "${1:-}" = reclaim ]; then
    curl -sf --max-time 120 --unix-socket "$SOCK" -X POST http://localhost/noodle/disk/reclaim >/dev/null
    shrunk || { echo "data.img kept the volume after noodle disk reclaim"; return 1; }
  else wait_for 30 shrunk || { echo "data.img kept the volume 30 s after docker volume rm"; return 1; }; fi
}
t_disk_shrinks_after_a_cleanup_while_nothing_runs() { cleanup_while_asleep; }
t_disk_reclaim_after_a_cleanup_while_nothing_runs() { cleanup_while_asleep reclaim; }
t_engine_system_df_reports_usage() {
  sleeper e2e-df
  local out; out=$(d system df --format '{{.Type}} {{.TotalCount}} {{.Active}}')
  has "$out" "Images "
  has "$out" "Containers "
  has "$out" "Local Volumes "
  # the running container and the image it uses are both counted as active
  [ "$(printf '%s\n' "$out" | awk '$1=="Containers"{print $NF}')" -ge 1 ]
  [ "$(printf '%s\n' "$out" | awk '$1=="Images"{print $NF}')" -ge 1 ]
  has "$(d system df -v)" e2e-df
}
t_engine_events_stream_reports_activity() {
  local out=$WORK/events.out
  d events --format '{{.Type}} {{.Action}}' >"$out" 2>&1 &
  local ev=$!
  sleep 1
  d run --rm --name e2e-ev "$IMG" true
  sleep 1
  kill "$ev" 2>/dev/null; wait "$ev" 2>/dev/null || true
  has "$(cat "$out")" "container create"
  has "$(cat "$out")" "container start"
  has "$(cat "$out")" "container die"
}

t_engine_events_filters_and_since_until_work() {
  d network create e2e-evnet >/dev/null
  d run --name e2e-evf --label e2e.ev=1 "$IMG" sh -c 'exit 4' || true
  d rm e2e-evf >/dev/null
  sleep 1
  local now; now=$(date +%s)
  local out; out=$(d events --since 60s --until "$now" --filter container=e2e-evf --format '{{.Type}}:{{.Action}}' | tr '\n' ' ')
  has "$out" "container:create"; has "$out" "container:start"; has "$out" "container:die"; has "$out" "container:destroy"
  eq "$(d events --since 60s --until "$now" --filter container=e2e-evf --filter event=die --format '{{.Action}} {{.Actor.Attributes.exitCode}}')" "die 4"
  eq "$(d events --since 60s --until "$now" --filter container=e2e-evf --filter event=die --format '{{.Actor.Attributes.name}} {{.Actor.Attributes.image}}')" "e2e-evf $IMG"
  eq "$(d events --since 60s --until "$now" --filter container=e2e-evf --filter label=e2e.ev=1 --filter event=create --format '{{.Action}}')" create
  eq "$(d events --since 60s --until "$now" --filter container=e2e-evf --filter label=e2e.ev=2 --format '{{.Action}}')" ""
  has "$(d events --since 60s --until "$now" --filter type=network --filter network=e2e-evnet --format '{{.Type}}:{{.Action}}')" "network:create"
}
