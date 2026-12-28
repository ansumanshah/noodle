#!/usr/bin/env bash
# Runs real MCP servers (npm and PyPI) and Agent's containers through the app's own code on an isolated noodled: tests/tool-servers.sh
# Needs `just daemon` and `swift build --package-path app --build-tests` first. Downloads public images and packages.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ -z "${NOODLE_VM_LOCK_HELD:-}" ]; then
  exec /usr/bin/lockf -k "${NOODLE_VM_LOCK:-/tmp/noodle-vm.lock}" /usr/bin/env NOODLE_VM_LOCK_HELD=1 bash "$0" "$@"
fi
export NOODLE_RESOURCES=${NOODLE_RESOURCES:-$ROOT/build/resources}
NOODLE_HOME=$(mktemp -d /tmp/noodle-tools.XXXXXX)
export NOODLE_HOME
pid= web=
cleanup() {
  trap - EXIT INT TERM
  [ -z "$web" ] || kill "$web" 2>/dev/null || true
  if [ -n "$pid" ]; then
    kill -TERM "$pid" 2>/dev/null || true
    for _ in $(seq 1 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -rf "$NOODLE_HOME"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
"${NOODLED:-$ROOT/.build/release/noodled}" >"$NOODLE_HOME/noodled.log" 2>&1 &
pid=$!
socket=$NOODLE_HOME/run/docker.sock
for _ in $(seq 1 120); do
  curl -sf --max-time 2 --unix-socket "$socket" http://localhost/_ping >/dev/null 2>&1 && break
  kill -0 "$pid" 2>/dev/null || { tail -n 10 "$NOODLE_HOME/noodled.log" >&2; exit 1; }
  sleep 0.25
done
# A server on this Mac that answers, so "the tool server cannot reach it" proves something.
mkdir "$NOODLE_HOME/web"
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$NOODLE_HOME/web" >/dev/null 2>&1 &
web=$!
status=0
NOODLE_NO_ACTIVATE=1 NOODLE_TOOLS_SOCKET=$socket NOODLE_TOOLS_MAC_PORT=$port swift test --skip-build --package-path "$ROOT/app" --filter 'ToolServersLive|ChatAgentLive' >"$NOODLE_HOME/tests.log" 2>&1 || status=$?
cat "$NOODLE_HOME/tests.log"
grep -Eq 'Test run with [1-9][0-9]* tests' "$NOODLE_HOME/tests.log" || { echo "no tests ran: build them first" >&2; status=1; }
[ "$status" = 0 ] || tail -n 30 "$NOODLE_HOME/noodled.log" >&2
left=$(curl -s --unix-socket "$socket" 'http://localhost/containers/json?all=1')
[ "$left" = "[]" ] || { echo "containers left behind: $left" >&2; status=1; }
exit "$status"
