#!/usr/bin/env bash
# The first docker command starts the engine, and nothing else does. Uses the real launchd with a throwaway label, home and
# Docker configuration; ~/.noodle, ~/.docker and the installed agent are never touched. Boots no VM.
#   tests/first-command-start.sh        needs `just daemon tools`
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
NOODLE=${NOODLE_BIN:-$ROOT/.build/out/Products/Release/noodle}; NOODLE=$(cd "$(dirname "$NOODLE")" && pwd)/noodle
DOCKER=${DOCKER_BIN:-$ROOT/build/tools/docker}
DOCKER=$(cd "$(dirname "$DOCKER")" && pwd)/docker
[ -x "$NOODLE" ] && [ -x "$(dirname "$NOODLE")/noodled" ] && [ -x "$DOCKER" ] || { echo "first-command-start: run 'just daemon tools' first" >&2; exit 2; }
W=$(mktemp -d /tmp/noodle-first.XXXXXX)
# launchd cannot start a program from an external disk without a permission prompt, and the build may be on one.
mkdir "$W/bin"; cp "$NOODLE" "$(dirname "$NOODLE")/noodled" "$W/bin/"; NOODLE=$W/bin/noodle
cp -RL "${NOODLE_RESOURCES:-$ROOT/build/resources}" "$W/resources"; export NOODLE_RESOURCES=$W/resources
export NOODLE_AGENT_LABEL=dev.getnoodle.test.first$$
export HOME=$W/home NOODLE_HOME=$W/noodle DOCKER_CONFIG=$W/home/.docker DOCKER_CLI_HINTS=false SHELL=/bin/zsh
unset DOCKER_HOST DOCKER_CONTEXT NOODLE_NO_LAUNCHCTL NOODLE_LAUNCHCTL
export PATH=$(dirname "$DOCKER"):/usr/bin:/bin:/usr/sbin:/sbin
mkdir -p "$HOME" "$DOCKER_CONFIG"
JOB=gui/$(id -u)/$NOODLE_AGENT_LABEL SOCK=$NOODLE_HOME/run/docker.sock PLIST=$HOME/Library/LaunchAgents/$NOODLE_AGENT_LABEL.plist
poll='' watchdog=''
# Every wait has a limit, and the whole run too: a background loop that outlived the script once held its caller for good.
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
launchctl() { limit 30 /bin/launchctl "$@"; }
cleanup() {
  trap - EXIT INT TERM
  [ -z "$poll" ] || kill "$poll" 2>/dev/null || true
  [ -z "$watchdog" ] || kill "$watchdog" 2>/dev/null || true
  launchctl bootout "$JOB" >/dev/null 2>&1 || true
  sleep 1; rm -rf "$W"
}
trap cleanup EXIT
trap 'echo "FAIL stopped before the end" >&2; exit 1' INT TERM
( n=0; while [ $n -lt 600 ] && [ -d "$W" ]; do sleep 1; n=$((n + 1)); done; kill -TERM $$ 2>/dev/null ) >/dev/null 2>&1 & watchdog=$!
fail() { echo "FAIL $1" >&2; tail -20 "$NOODLE_HOME/noodled.log" >&2 2>/dev/null || true; exit 1; }
ok() { echo "ok   $1"; }
runs() { launchctl print "$JOB" | awk '/runs = /{print $3; exit}'; }
asleep() { [ "$(launchctl print "$JOB" | awk '/state = /{print $3" "$4; exit}')" = "not running" ]; }
server() { limit 30 "$DOCKER" --context noodle version --format '{{.Server.Version}}'; }
stopped() { limit 40 "$NOODLE" stop >"$W/stop.out" || fail "stop: $(cat "$W/stop.out")"; asleep || fail 'the engine still runs after stop'; }

limit 60 "$NOODLE" setup --no-start --no-use >"$W/setup.out" 2>&1 || fail "setup: $(cat "$W/setup.out")"
# launchd runs the program once to set the socket up; with no client it exits again.
for _ in $(seq 50); do asleep && break; sleep 0.1; done
base=$(runs); asleep && [ "$base" -le 1 ] || fail 'setup --no-start started the engine'
[ "$(readlink "$HOME/.docker/run/docker.sock")" = "$SOCK" ] || fail 'the default socket is not linked'
ok 'setup --no-start leaves the engine stopped and the socket ready'
for key in StandardOutPath StandardErrorPath; do
  if plutil -extract "$key" raw "$PLIST" >/dev/null 2>&1; then fail "launchd still opens $key on the data disk"; fi
done
ok 'launchd can start the engine without opening files in the data folder'

limit 20 "$NOODLE" status >"$W/status" && fail 'status says the engine runs'
grep -q 'engine:   stopped' "$W/status" || fail 'status text'
limit 60 "$NOODLE" doctor >/dev/null 2>&1 || true
limit 30 "$NOODLE" machine list >/dev/null 2>&1 || true
limit 40 "$NOODLE" stop | grep -q 'Already stopped' || fail 'stop of a stopped engine'
sleep 1; asleep && [ "$(runs)" = "$base" ] || fail 'looking at the engine started it'
[ -S "$SOCK" ] || fail 'doctor removed the socket'
ok 'status, doctor and stop do not start it'

pids=''; for i in $(seq 20); do server >"$W/v$i" 2>&1 & pids="$pids $!"; done
for p in $pids; do wait "$p" || fail "a command failed: $(cat "$W"/v* | sort -u | head -3)"; done
[ "$(runs)" = $((base + 1)) ] || fail "20 commands started $(($(runs) - base)) engines"
ok '20 docker commands at once start one engine, and all are answered'

stopped; grep -q 'The next docker command starts it again' "$W/stop.out" || fail 'stop does not say what starts it again'
sleep 3; asleep && [ "$(runs)" = $((base + 1)) ] || fail 'the engine came back on its own'
curl -fsS --max-time 30 --unix-socket "$HOME/.docker/run/docker.sock" http://d/_ping | grep -q OK || fail 'the default socket does not start it'
stopped; server >/dev/null || fail 'a command right after stop failed'
ok 'stop lasts until the next command, also through ~/.docker/run/docker.sock'

# Clients that keep asking while the engine shuts down must not bring it back.
( while [ -d "$W" ] && [ ! -e "$W/done" ]; do limit 20 "$NOODLE" status >/dev/null 2>&1 || true; done ) & poll=$!
n=$(runs); stopped; sleep 2; touch "$W/done"; wait $poll; poll=''
asleep && [ "$(runs)" = "$n" ] || fail 'status during a stop started the engine again'
ok 'status polled during a stop does not bring it back'

chmod 500 "$NOODLE_HOME"; mv "$NOODLE_HOME/run/noodled.lock" "$W/lock" 2>/dev/null || true; mkdir "$NOODLE_HOME/run/noodled.lock"
why=$(server 2>&1) && fail 'an engine that cannot start answered'
case $why in *'cannot start'*) ;; *) fail "no reason given: $why" ;; esac
rmdir "$NOODLE_HOME/run/noodled.lock"; chmod 700 "$NOODLE_HOME"
sleep 6; server >/dev/null || fail 'no recovery after a failed start'
ok 'a start that fails answers with the reason'

# An agent from an older Noodle: `noodle start` brings it up to date.
stopped; launchctl bootout "$JOB"; sleep 1
plutil -remove Sockets "$PLIST"; plutil -remove ThrottleInterval "$PLIST"
plutil -insert StandardOutPath -string "$NOODLE_HOME/noodled.log" "$PLIST"
plutil -insert StandardErrorPath -string "$NOODLE_HOME/noodled.log" "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
limit 40 "$NOODLE" start >/dev/null || fail 'start with an old agent'
if plutil -extract StandardErrorPath raw "$PLIST" >/dev/null 2>&1; then fail 'upgraded agent still depends on the data disk'; fi
grep -q 'noodled: listening' "$NOODLE_HOME/noodled.log" || fail 'the running engine did not write its own log'
stopped; server >/dev/null || fail 'the updated agent does not start the engine'
ok 'noodle start updates an older agent'

# The daemon opens its own log after starting. A replaced log must not redirect writes.
stopped
mv "$NOODLE_HOME/noodled.log" "$W/log"
touch "$W/unrelated"
ln -s "$W/unrelated" "$NOODLE_HOME/noodled.log"
why=$(server 2>&1) && fail 'an engine with a linked log started'
case $why in *'cannot open engine log'*) ;; *) fail 'no explanation for the linked log' ;; esac
[ ! -s "$W/unrelated" ] || fail 'the engine wrote through a log link'
unlink "$NOODLE_HOME/noodled.log"
mv "$W/log" "$NOODLE_HOME/noodled.log"
sleep 2
server >/dev/null || fail 'no recovery after restoring the engine log'
ok 'the engine refuses a linked log and recovers when restored'

# An engine from before this feature, after a rollback, cannot take the socket: launchd would start it over and over.
stopped; cp "$PLIST" "$W/agent"; printf '#!/bin/sh\necho old >>"%s"\nsleep 1\n' "$W/old.runs" >"$W/noodled"; chmod +x "$W/noodled"
plutil -replace ProgramArguments -json "[\"$W/noodled\"]" "$PLIST"
limit 40 "$NOODLE" start >/dev/null 2>&1 || true
[ "$(plutil -extract Sockets raw "$PLIST" 2>/dev/null)" = '' ] || fail 'an older engine still has the socket in its agent'
sleep 4; [ "$(wc -l <"$W/old.runs")" -eq 1 ] || fail "an older engine ran $(wc -l <"$W/old.runs") times"
cp "$W/agent" "$PLIST"; launchctl bootout "$JOB" || true; sleep 1
limit 40 "$NOODLE" start >/dev/null || fail 'start with the newer engine back'
ok 'an engine from before this feature is not started over and over'

# launchd cannot make a socket on another disk, so a data folder there must not change where it holds it.
case $(plutil -extract Sockets.Docker.SockPathName raw "$PLIST") in "$HOME"/Library/LaunchAgents/*) ;; *) fail 'launchd holds the socket in the data folder' ;; esac
ok 'launchd holds the socket beside its agent, not in the data folder'

# The app deleted without uninstalling, while its engine runs. An app that is being replaced is not a deleted one.
use_app() {
  launchctl bootout "$JOB" >/dev/null 2>&1 || true; sleep 1
  mkdir -p "$W/Apps/Noodle.app/Contents"; cp -c "$(dirname "$NOODLE")/noodled" "$W/Apps/Noodle.app/Contents/noodled"
  plutil -replace ProgramArguments -json "[\"$W/Apps/Noodle.app/Contents/noodled\"]" "$W/agent"; cp "$W/agent" "$PLIST"
  limit 40 "$NOODLE" start >/dev/null || fail 'the engine in the app does not start'
  pgrep -f "$W/Apps/Noodle.app/Contents/noodled" >/dev/null || fail 'the engine is not the one in the app'
}
stopped; use_app
rm "$W/Apps/Noodle.app/Contents/noodled"; stopped
[ -e "$PLIST" ] && launchctl print "$JOB" >/dev/null 2>&1 || fail 'a half-written app lost its agent'
use_app; rm -rf "$W/Apps/Noodle.app"
launchctl kill SIGTERM "$JOB"
for _ in $(seq 100); do launchctl print "$JOB" >/dev/null 2>&1 || break; sleep 0.2; done
launchctl print "$JOB" >/dev/null 2>&1 && fail 'the agent of a deleted app is still loaded'
for left in "$PLIST" "${PLIST%.plist}.sock"; do [ ! -e "$left" ] || fail "a deleted app left $left"; done
[ "$(grep -c 'LaunchAgent was set aside' "$NOODLE_HOME/noodled.log")" -eq 1 ] || fail 'an engine whose app was there took it for deleted'
limit 10 "$DOCKER" --context noodle version >"$W/gone" 2>&1 && fail 'docker answered without an engine'
grep -qiE '(cannot|failed to) connect' "$W/gone" || fail "docker did not fail at once: $(cat "$W/gone")"
ok 'an engine whose app was deleted takes its agent out of the way, and docker commands fail at once'

# The app is not back: doctor says so. Then it is, put back or replaced by hand, and everything works as before.
limit 30 "$NOODLE" doctor >"$W/doctor" 2>&1 && fail 'doctor calls a deleted app healthy'
grep -q 'moved or missing Noodle engine' "$W/doctor" || fail "doctor does not name the missing app: $(cat "$W/doctor")"
[ ! -e "$PLIST" ] || fail 'the agent came back without its app'
mkdir -p "$W/Apps/Noodle.app/Contents"; cp -c "$(dirname "$NOODLE")/noodled" "$W/Apps/Noodle.app/Contents/noodled"
limit 40 "$NOODLE" start >"$W/start.out" 2>&1 || fail "start after the app came back: $(cat "$W/start.out")"
cmp -s "$W/agent" "$PLIST" || fail 'the agent that came back is not the one setup wrote'
stopped; server >/dev/null || fail 'a docker command does not start the engine of an app that came back'
pgrep -f "$W/Apps/Noodle.app/Contents/noodled" >/dev/null || fail 'the engine is not the one in the app that came back'
ok 'an app that comes back has its agent again'

limit 60 "$NOODLE" uninstall >"$W/un" 2>&1 || fail "uninstall: $(cat "$W/un")"
launchctl print "$JOB" >/dev/null 2>&1 && fail 'uninstall left the agent loaded'
[ ! -L "$HOME/.docker/run/docker.sock" ] && [ ! -e "$SOCK" ] && [ ! -e "${PLIST%.plist}.sock" ] || fail 'uninstall left a socket'
ok 'uninstall leaves nothing that could start it'
