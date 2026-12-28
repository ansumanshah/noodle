#!/usr/bin/env bash
# A damaged Linux disk is repaired when Noodle starts, through the real daemon and docker CLI.
#   tests/disk-repair.sh
# 1. Recorded errors: the disk is repaired before the boot, the volume data is there, the original is removed after the start.
# 2. A disk Linux cannot mount (broken group descriptors, nothing recorded): the guest powers off, the disk is repaired and
#    the same `docker run` succeeds. The damaged original is kept and `noodle doctor` names it.
# Isolation: a fresh NOODLE_HOME and DOCKER_CONFIG. Env: NOODLED, NOODLE_BIN, NOODLE_RESOURCES, DOCKER_BIN, E2E_IMAGE.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
IMG=${E2E_IMAGE:-alpine:3.22}
DOCKER=${DOCKER_BIN:-$ROOT/build/tools/docker}
[ "${DOCKER#/}" != "$DOCKER" ] || DOCKER=$ROOT/$DOCKER
NOODLED=${NOODLED:-$ROOT/.build/release/noodled}
NOODLE=${NOODLE_BIN:-$ROOT/.build/release/noodle}
export NOODLE_RESOURCES=${NOODLE_RESOURCES:-$ROOT/build/resources}
WORK=$(mktemp -d /tmp/ndrep.XXXXXX)
export NOODLE_HOME=$WORK/h DOCKER_CONFIG=$WORK/cfg DOCKER_HOST=unix://$WORK/h/run/docker.sock DOCKER_CLI_HINTS=false
mkdir -p "$NOODLE_HOME" "$DOCKER_CONFIG"
cp "$NOODLED" "$WORK/noodled"
codesign --force --sign - --timestamp=none --entitlements "$ROOT/Resources/noodled.entitlements" "$WORK/noodled" 2>/dev/null
DISK=$NOODLE_HOME/data.img
PID=""
stop() {
  [ -n "$PID" ] || return 0
  kill -TERM "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
  PID=""
}
trap 'stop; rm -rf "$WORK"' EXIT
fail() { echo "FAIL $*"; tail -20 "$WORK/noodled.log"; exit 1; }
start() {
  "$WORK/noodled" >>"$WORK/noodled.log" 2>&1 & PID=$!
  for _ in $(seq 1 100); do curl -sf --unix-socket "$NOODLE_HOME/run/docker.sock" http://x/_ping >/dev/null && return 0; sleep 0.1; done
  fail "the engine did not start"
}
read_volume() { timeout -k 5 90 "$DOCKER" run --rm -v keep:/v "$IMG" sh -c 'cat /v/canary; md5sum </v/big'; }
damage() { python3 -I -c 'import sys; f=open(sys.argv[1],"r+b"); f.seek(int(sys.argv[2])); f.write(bytes.fromhex(sys.argv[3])*int(sys.argv[4]))' "$DISK" "$@"; }

start
"$DOCKER" run --rm -v keep:/v "$IMG" sh -c 'echo canary >/v/canary; head -c 67108864 /dev/urandom >/v/big; sync' 2>/dev/null || fail "could not write the volume"
expect=$(read_volume)
stop

damage 1082 0200 1   # s_state = EXT4_ERROR_FS
start
[ "$(read_volume)" = "$expect" ] || fail "volume data differs after repairing recorded errors"
grep -q "repaired the Linux disk" "$WORK/noodled.log" || fail "recorded errors were not repaired"
[ ! -e "$DISK.before-repair" ] || fail "the original was not removed after a good start"
stop
echo "ok   recorded errors repaired, volume data intact"

damage 4096 a5 4096   # group descriptors
start
began=$SECONDS
[ "$(read_volume)" = "$expect" ] || fail "volume data differs after repairing an unmountable disk"
[ -e "$DISK.damaged-original" ] || fail "the damaged original was not kept"
[ $((SECONDS - began)) -lt 40 ] || fail "the repair waited for the boot timeout"
findings=$("$NOODLE" doctor 2>&1 || true)   # exits 1 when it has something to say
[[ $findings == *damaged-original* ]] || fail "noodle doctor does not name the kept original"
stop
"$NOODLE_RESOURCES/e2fsck" -fn "$DISK" >/dev/null 2>&1 || fail "the repaired disk does not check clean"
echo "ok   unmountable disk repaired in $((SECONDS - began)) s, volume data intact, original kept"
echo "PASS disk-repair"
