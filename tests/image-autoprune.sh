#!/usr/bin/env bash
# Unused images are removed after `image_prune_days`: with the setting at 7, an image last used 8 days ago goes, an
# equally old image that a container just used stays, and a volume is untouched. Prints one JSON object on stdout.
#
#   tests/image-autoprune.sh
#
# Eight days are faked by stopping the daemon and moving the stamps in state.json back. The check itself is the real
# one: it runs in the quiet window about 20 s after the last API call. Starts its own noodled and NOODLE_HOME under
# the VM lock (same lock as tests/e2e.sh), removes both on exit. Needs `just daemon tools`.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [ -z "${NOODLE_VM_LOCK_HELD:-}" ]; then
  exec /usr/bin/lockf -k "${NOODLE_VM_LOCK:-/tmp/noodle-vm.lock}" /usr/bin/env NOODLE_VM_LOCK_HELD=1 bash "$0" "$@"
fi
USED=${MEMORY_IMAGE:-alpine:3.22}
STALE=${AUTOPRUNE_IMAGE:-busybox:1.37}
DOCKER=${DOCKER_BIN:-$ROOT/build/tools/docker}
NOODLED=${NOODLED:-$ROOT/.build/release/noodled}
NOODLE=${NOODLE:-$ROOT/.build/release/noodle}
export NOODLE_NO_ACTIVATE=1
fail() { echo "image-autoprune: $*" >&2; exit 1; }

HOME_DIR=$(mktemp -d /tmp/nap.XXXXXX) # short: unix socket paths are limited to 104 bytes
export NOODLE_HOME=$HOME_DIR NOODLE_RESOURCES=${NOODLE_RESOURCES:-$ROOT/build/resources}
export DOCKER_HOST=unix://$HOME_DIR/run/docker.sock DOCKER_CONFIG=$HOME_DIR/cfg
mkdir -p "$DOCKER_CONFIG"
DPID=""
stop_daemon() {
  [ -n "$DPID" ] || return 0
  kill -TERM "$DPID" 2>/dev/null
  for _ in $(seq 1 100); do kill -0 "$DPID" 2>/dev/null || break; sleep 0.1; done
  kill -KILL "$DPID" 2>/dev/null
  DPID=""
}
start_daemon() {
  "$NOODLED" >>"$HOME_DIR/noodled.log" 2>&1 &
  DPID=$!
  for _ in $(seq 1 300); do
    curl -sf --max-time 2 --unix-socket "$HOME_DIR/run/docker.sock" http://localhost/_ping >/dev/null 2>&1 && return 0
    kill -0 "$DPID" 2>/dev/null || break
    sleep 0.1
  done
  fail "daemon did not answer"
}
cleanup() { trap - EXIT INT TERM; stop_daemon; rm -rf "$HOME_DIR"; }
trap cleanup EXIT
trap 'exit 130' INT TERM
has() { timeout 30 "$DOCKER" image inspect "$1" >/dev/null 2>&1 && echo true || echo false; }

"$NOODLE" disk autoprune 7 >/dev/null || fail "could not turn autoprune on"
start_daemon
timeout 300 "$DOCKER" pull -q "$USED" >/dev/null || fail "pull $USED"
timeout 300 "$DOCKER" pull -q "$STALE" >/dev/null || fail "pull $STALE"
timeout 60 "$DOCKER" run --rm -v keep:/keep "$USED" sh -c 'echo kept >/keep/f' || fail "write volume"
sleep 35 # first check: both images are stamped, nothing is a week old
fresh="$(has "$USED") $(has "$STALE")"
stop_daemon
# Both images now look last used 8 days ago.
python3 - "$HOME_DIR/state.json" <<'PY' || fail "state.json has no image stamps"
import datetime, json, sys
p = sys.argv[1]; s = json.load(open(p)); stamps = s["imageLastUsed"]
assert len(stamps) >= 2, stamps
for k, v in stamps.items():
    if isinstance(v, str):
        t = datetime.datetime.fromisoformat(v.replace("Z", "+00:00")) - datetime.timedelta(days=8)
        stamps[k] = t.strftime("%Y-%m-%dT%H:%M:%SZ")
    else:
        stamps[k] = v - 8 * 86400
json.dump(s, open(p, "w"))
PY
start_daemon
timeout 60 "$DOCKER" run --rm "$USED" true || fail "run $USED" # a use today: this one must stay
sleep 35
used=$(has "$USED"); stale=$(has "$STALE")
kept=$(timeout 60 "$DOCKER" run --rm -v keep:/keep "$USED" cat /keep/f 2>/dev/null)
printf '{"commit":"%s","both_kept_when_fresh":"%s","used_image_kept":%s,"stale_image_present":%s,"volume_intact":%s}\n' \
  "$(git -C "$ROOT" rev-parse --short HEAD)" "$fresh" "$used" "$stale" "$([ "$kept" = kept ] && echo true || echo false)"
[ "$fresh" = "true true" ] || fail "an image was removed before it was 7 days unused"
[ "$used" = true ] || fail "$USED was used today and was removed"
[ "$stale" = false ] || fail "$STALE was unused for 8 days and is still here: $(grep -i 'unused\|prune' "$HOME_DIR/noodled.log" | tail -3)"
[ "$kept" = kept ] || fail "volume changed"
