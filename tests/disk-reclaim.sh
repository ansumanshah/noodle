#!/usr/bin/env bash
# Disk space returns to the Mac: pull an image, remove it, run `noodle disk reclaim`, and the blocks `data.img` holds
# on the host go down while a volume written before keeps its contents. Prints one JSON object on stdout.
#
#   tests/disk-reclaim.sh
#
# Starts its own noodled and NOODLE_HOME under the VM lock (same lock as tests/e2e.sh), removes both on exit.
# DISK_AUTO=1 waits for the automatic trim in the quiet window instead of running the command.
# DISK_IMAGE picks the image (default python:3.13-slim, about 120 MiB unpacked); DISK_MIN_MIB is the least the
# reclaim must free (default 64). Needs `just daemon tools`.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [ -z "${NOODLE_VM_LOCK_HELD:-}" ]; then
  exec /usr/bin/lockf -k "${NOODLE_VM_LOCK:-/tmp/noodle-vm.lock}" /usr/bin/env NOODLE_VM_LOCK_HELD=1 bash "$0" "$@"
fi
IMG=${DISK_IMAGE:-python:3.13-slim}
SMALL=${MEMORY_IMAGE:-alpine:3.22}
MIN=${DISK_MIN_MIB:-64}
DOCKER=${DOCKER_BIN:-$ROOT/build/tools/docker}
NOODLED=${NOODLED:-$ROOT/.build/release/noodled}
NOODLE=${NOODLE:-$ROOT/.build/release/noodle}
export NOODLE_NO_ACTIVATE=1
fail() { echo "disk-reclaim: $*" >&2; exit 1; }

HOME_DIR=$(mktemp -d "${E2E_HOME_ROOT:-/tmp}/ndr.XXXXXX") || exit 2 # short: unix socket paths are limited to 104 bytes
export NOODLE_HOME=$HOME_DIR NOODLE_RESOURCES=${NOODLE_RESOURCES:-$ROOT/build/resources}
export DOCKER_HOST=unix://$HOME_DIR/run/docker.sock DOCKER_CONFIG=$HOME_DIR/cfg
mkdir -p "$DOCKER_CONFIG"
printf '{"idle_sleep_seconds":300}' >"$HOME_DIR/vm.json" # a sleeping VM would hide a trim that needs the guest
DPID=""
cleanup() {
  trap - EXIT INT TERM
  if [ -n "$DPID" ]; then
    kill -TERM "$DPID" 2>/dev/null
    for _ in $(seq 1 100); do kill -0 "$DPID" 2>/dev/null || break; sleep 0.1; done
    kill -KILL "$DPID" 2>/dev/null
  fi
  rm -rf "$HOME_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

"$NOODLED" >"$HOME_DIR/noodled.log" 2>&1 &
DPID=$!
ok=0
for _ in $(seq 1 300); do
  curl -sf --max-time 2 --unix-socket "$HOME_DIR/run/docker.sock" http://localhost/_ping >/dev/null 2>&1 && { ok=1; break; }
  kill -0 "$DPID" 2>/dev/null || break
  sleep 0.1
done
[ "$ok" = 1 ] || fail "daemon did not answer"

mib() { echo $(($(stat -f %b "$HOME_DIR/data.img") / 2048)); } # 512-byte blocks, as `ls -ls` counts them
reclaim() { timeout 600 "$NOODLE" disk reclaim --json || fail "noodle disk reclaim failed: $(tail -3 "$HOME_DIR/noodled.log")"; }

timeout 300 "$DOCKER" pull -q "$SMALL" >/dev/null || fail "pull $SMALL"
# Data that must survive the trim: 32 MiB of random bytes in a volume, checksummed inside the guest.
sum0=$(timeout 120 "$DOCKER" run --rm -v keep:/keep "$SMALL" sh -c 'dd if=/dev/urandom of=/keep/data bs=1M count=32 2>/dev/null; sync; md5sum </keep/data') || fail "write volume"
reclaim >/dev/null # blocks freed before the image arrives are not this test's
base=$(mib)
timeout 600 "$DOCKER" pull -q "$IMG" >/dev/null || fail "pull $IMG"
timeout 120 "$DOCKER" run --rm "$IMG" true || fail "run $IMG"
sync; peak=$(mib)
timeout 120 "$DOCKER" rmi -f "$IMG" >/dev/null || fail "rmi $IMG"
sync; removed=$(mib)
# DISK_AUTO=1 proves the automatic path instead: no command, only the quiet-window reclaim 20 s after the last API call.
ms() { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
t0=$(ms)
if [ -n "${DISK_AUTO:-}" ]; then sleep 40; out=null; else out=$(reclaim); fi
took=$(($(ms) - t0))
after=$(mib)
sum1=$(timeout 120 "$DOCKER" run --rm -v keep:/keep "$SMALL" sh -c 'md5sum </keep/data') || fail "read volume"
printf '{"commit":"%s","image":"%s","base_mib":%s,"with_image_mib":%s,"after_rmi_mib":%s,"after_reclaim_mib":%s,"reclaim_ms":%s,"cli":%s,"volume_intact":%s}\n' \
  "$(git -C "$ROOT" rev-parse --short HEAD)" "$IMG" "$base" "$peak" "$removed" "$after" "$took" "$out" "$([ "$sum0" = "$sum1" ] && echo true || echo false)"
[ "$sum0" = "$sum1" ] || fail "volume changed across the trim"
[ $((peak - after)) -ge "$MIN" ] || fail "data.img held ${peak} MiB with the image and ${after} MiB after the reclaim; expected at least ${MIN} MiB back"
