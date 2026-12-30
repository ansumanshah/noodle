#!/usr/bin/env bash
# Exercise the login item with real launchd, an empty data folder and two private labels.
# NOODLE_BIN=.build/debug/noodle bash tests/login-start.sh
set -euo pipefail
source_cli=${NOODLE_BIN:?set NOODLE_BIN}
work=$(mktemp -d /tmp/ndlogin.XXXXXX)
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export HOME="$work/h" NOODLE_HOME="$work/n" DOCKER_CONFIG="$work/h/.docker"
export NOODLE_AGENT_LABEL="dev.getnoodle.test.login.$$"
unset DOCKER_HOST DOCKER_CONTEXT NOODLE_LAUNCHCTL NOODLE_NO_LAUNCHCTL
domain="gui/$(id -u)"
job="$domain/$NOODLE_AGENT_LABEL"
agent="$HOME/Library/LaunchAgents/$NOODLE_AGENT_LABEL.plist"
login="${agent%.plist}.login.plist"
cli="$HOME/.local/bin/noodle"
socket="$NOODLE_HOME/run/docker.sock"
cleanup() {
  timeout 20 launchctl bootout "$job.login" >/dev/null 2>&1 || true
  timeout 20 launchctl bootout "$job" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$(dirname "$agent")" "$(dirname "$cli")" "$NOODLE_HOME/run"
cp "$source_cli" "$cli"
cp "$(dirname "$source_cli")/noodled" "$work/noodled"
# Seed a pre-socket setup so the login client must also upgrade it on first start.
python3 - "$agent" "$cli" "$work/noodled" <<'PY'
import hashlib, json, os, pathlib, plistlib, sys
agent, cli, daemon = map(pathlib.Path, sys.argv[1:])
root = pathlib.Path(os.environ['NOODLE_HOME'])
digest = hashlib.sha256(cli.read_bytes()).hexdigest()
(root / 'setup.json').write_text(json.dumps({'cli-sha256': 'sha256:' + digest}))
agent.write_bytes(plistlib.dumps(dict(Label=os.environ['NOODLE_AGENT_LABEL'], RunAtLoad=False,
    KeepAlive=False, ProgramArguments=[str(daemon)], ProcessType='Standard',
    EnvironmentVariables=dict(NOODLE_HOME=str(root), HOME=os.environ['HOME']))))
PY
timeout 30 launchctl bootstrap "$domain" "$agent"
timeout 20 "$cli" startup --login
python3 - "$login" "$cli" <<'PY'
import os, plistlib, sys
p = plistlib.load(open(sys.argv[1], 'rb'))
assert p['Label'] == os.environ['NOODLE_AGENT_LABEL'] + '.login'
assert p['ProgramArguments'] == [sys.argv[2], 'start']
assert p['RunAtLoad'] and not p['KeepAlive']
for key in ['HOME', 'NOODLE_AGENT_LABEL', 'NOODLE_HOME']:
    assert p['EnvironmentVariables'][key] == os.environ[key]
PY
stopped() {
  local code=0
  timeout 10 "$cli" status --json >"$work/status" || code=$?
  [ "$code" -eq 3 ]
}
stopped
timeout 30 launchctl bootstrap "$domain" "$login"
for _ in $(seq 100); do
  if timeout 5 launchctl print "$job.login" | grep -q 'last exit code = 0'; then break; fi
  sleep 0.25
done
timeout 20 "$cli" status --json >"$work/status"
python3 - "$work/status" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert s['daemon']['reachable']
assert s['launchAgent'] == dict(installed=True, socketConfigured=True, startAtLogin=True)
PY
[ "$(readlink "$socket")" = "${agent%.plist}.sock" ]
timeout 20 "$cli" startup --no-login
[ ! -e "$login" ]
timeout 15 "$cli" status --json >/dev/null
timeout 35 "$cli" stop
sleep 2
stopped
curl -fsS --max-time 20 --unix-socket "$socket" http://d/_ping | grep -q OK
echo 'PASS login starts a legacy engine once, opt-out leaves it running, stop lasts until Docker connects'
