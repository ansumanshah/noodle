#!/usr/bin/env bash
# shellcheck shell=bash
# Lead-only VM + network acceptance with the real upstream plugin. Never starts a GUI.

model_runner_prepare() {
  [[ ${E2E_MODEL_RUNNER_INTEGRATED:-0} == 1 ]] || skip 'opt in to model downloads with E2E_MODEL_RUNNER_INTEGRATED=1'
  model_runner_prepare_plugin
}

# The real upstream plugin in a Docker folder of its own. Downloads no model.
model_runner_prepare_plugin() {
  if [[ ${NOODLE_E2E_EXTERNAL:-0} == 1 || -n ${E2E_SOCKET:-} ]]; then
    skip "model runner cases need an isolated Noodle home"
  fi
  local ctx cli upstream
  ctx=$(mkctx)
  cli=${NOODLE_BIN:-$(dirname "$NOODLED")/noodle}
  upstream=$ROOT/build/tools/cli-plugins/docker-model
  [[ -x $cli && -x $upstream ]] || skip 'build the CLI and run scripts/fetch-tools.sh for the pinned upstream plugin'
  mkdir -p "$ctx/docker/cli-plugins" "$NOODLE_HOME/tools/cli-plugins"
  cp -c "$upstream" "$NOODLE_HOME/tools/cli-plugins/docker-model" 2>/dev/null || cp "$upstream" "$NOODLE_HOME/tools/cli-plugins/docker-model"
  for plugin in docker-compose docker-buildx; do
    [[ ! -x "$ROOT/build/tools/cli-plugins/$plugin" ]] || ln -s "$ROOT/build/tools/cli-plugins/$plugin" "$ctx/docker/cli-plugins/$plugin"
  done
  python3 - "$cli" "$NOODLE_HOME" "$ctx/docker/cli-plugins/docker-model" <<'PY'
import pathlib, shlex, sys
cli, home, target = sys.argv[1:]
path = pathlib.Path(target)
path.write_text('#!/bin/sh\nexec ' + shlex.join([cli, '__tool-plugin', 'docker-model', home, target]) + ' "$@"\n')
path.chmod(0o700)
PY
  export DOCKER_CONFIG=$ctx/docker
  d model version >/dev/null || {
    echo 'Install the real Docker Model plugin before this acceptance run' >&2
    return 1
  }
  d model status --json >"$ctx/model-status.json" || {
    echo 'Model Runner discovery failed' >&2
    return 1
  }
  python3 - "$ctx/model-status.json" <<'PY'
import json, re, sys
status = json.load(open(sys.argv[1]))
assert status['running'] is True
assert re.fullmatch(r'http://host\.docker\.internal:[0-9]+/model-runner/[0-9a-f]{64}/v1/', status['endpoint'])
PY
}

# No model needed. The Mac's bridge address appears after the VM is ready, so the first container after a boot is the test.
t_model_runner_answers_containers_right_after_the_vm_wakes() {
  [[ ${NOODLE_E2E_EXTERNAL:-0} == 1 || -n ${E2E_SOCKET:-} ]] && skip "sleeping the VM needs an isolated Noodle home"
  local api="curl -sf --max-time 30 --unix-socket $SOCK" base others
  others=$(d ps -q)
  [ -z "$others" ] || skip "other containers keep the VM awake"
  base=$($api http://localhost/noodle/model-runner/connection | python3 -c 'import json,sys; print(json.load(sys.stdin)["host"])')
  sleep_vm() {
    $api -X POST http://localhost/noodle/vm/sleep >/dev/null
    $api http://localhost/noodle/vm/status | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin)["vmRunning"])'
  }
  wait_for 30 sleep_vm
  d run -i --rm "$IMG" sh -s "$base" >"$WORK/model-runner-wake.out" 2>&1 <<'SH' || { cat "$WORK/model-runner-wake.out"; return 1; }
origin=${1%%/model-runner/*}
wget -SO- -T 10 --post-data '{"model":"x"}' "$origin/v1/chat/completions" >/tmp/out 2>&1
grep -q ' 401 ' /tmp/out || { echo 'no 401 without the key:'; cat /tmp/out; exit 1; }
wget -SO- -T 10 "$1/v1/models" >/tmp/out 2>&1
grep -q ' 200 ' /tmp/out || { echo 'no model list with the key:'; cat /tmp/out; exit 1; }
SH
}

t_model_runner_cli_commands_work() (
  model_runner_prepare || exit 1
  local model=${E2E_DOCKER_MODEL:-hf.co/bartowski/Llama-3.2-1B-Instruct-GGUF:Q4_K_M}
  local ctx
  ctx=$(mkctx)
  trap 'd model unload --all >/dev/null 2>&1 || true; d model rm "$model" >/dev/null 2>&1 || true' EXIT
  d model ls --json >"$ctx/before.json"
  d model pull "$model"
  d model ls --json >"$ctx/after.json"
  python3 - "$ctx/after.json" "$model" <<'PY'
import json, sys
models = json.load(open(sys.argv[1]))
assert any(sys.argv[2] in model.get("tags", []) for model in models), models
PY
  d model inspect "$model" >"$ctx/inspect.json"
  nonempty "$(d model run "$model" 'hi')"
  d model ps >"$ctx/ps.txt"
  d model logs >"$ctx/logs.txt"
  d model unload --all
  d model rm "$model"
)

t_model_runner_pulls_a_model_from_an_oci_registry() (
  [[ -n ${E2E_DOCKER_OCI_MODEL:-} ]] || skip 'set E2E_DOCKER_OCI_MODEL to a public single-GGUF Hub ai/* artifact'
  model_runner_prepare || exit 1
  local model=$E2E_DOCKER_OCI_MODEL
  trap 'd model unload --all >/dev/null 2>&1 || true; d model rm "$model" >/dev/null 2>&1 || true' EXIT
  d model pull "$model"
  d model inspect "$model"
  nonempty "$(d model run "$model" 'hi')"
)

t_model_runner_works_with_compose_models() (
  model_runner_prepare || exit 1
  local model=${E2E_DOCKER_MODEL:-hf.co/bartowski/Llama-3.2-1B-Instruct-GGUF:Q4_K_M}
  local ctx
  ctx=$(mkctx)
  local dc=("$DOCKER" compose -p e2e-dmr -f "$ctx/compose.yaml")
  trap '"${dc[@]}" down -t 1 >/dev/null 2>&1 || true; d model unload --all >/dev/null 2>&1 || true; d model rm "$model" >/dev/null 2>&1 || true' EXIT
  set +x
  umask 077
  cat >"$ctx/compose.yaml" <<YAML
models:
  text-model:
    model: $model
services:
  probe:
    image: $IMG
    models: [text-model]
YAML
  cat >"$ctx/probe.sh" <<'SH'
set -eu
test -n "$TEXT_MODEL_URL"
test -n "$TEXT_MODEL_MODEL"
case "$TEXT_MODEL_URL" in
  http://host.docker.internal:*/model-runner/*/v1*) ;;
  *) echo 'Expected the authenticated host.docker.internal workload endpoint' >&2; exit 1 ;;
esac
body=$(printf '{"model":"%s","messages":[{"role":"user","content":"hi"}],"max_tokens":32,"stream":true}' "$TEXT_MODEL_MODEL")
url="${TEXT_MODEL_URL%/}/chat/completions"
origin=${TEXT_MODEL_URL%%/model-runner/*}
if wget -SO- -T 10 --header 'Content-Type: application/json' --post-data "$body" "$origin/v1/chat/completions" > /tmp/denied 2>&1; then
  echo 'Unauthenticated inference succeeded' >&2
  exit 1
fi
grep -q '401' /tmp/denied || { echo 'unauthenticated request was not refused with 401:' >&2; cat /tmp/denied >&2; exit 1; }
base=${TEXT_MODEL_URL%/v1*}
if wget -SO- -T 10 --header 'Content-Type: application/json' --post-data '{"all":true}' "$base/engines/unload" > /tmp/management 2>&1; then
  echo 'Workload model management succeeded' >&2
  exit 1
fi
grep -q '403' /tmp/management || { echo 'management was not refused with 403:' >&2; cat /tmp/management >&2; exit 1; }
wget -qO- -T 180 --header 'Content-Type: application/json' --post-data "$body" "$url"
SH
  "${dc[@]}" run --rm -T probe sh -s <"$ctx/probe.sh" >"$ctx/reply.sse"
  grep -Fq 'data: [DONE]' "$ctx/reply.sse" || { echo "no [DONE] in reply:"; head -c 2000 "$ctx/reply.sse"; return 1; }
  grep -Eq '"content"[[:space:]]*:[[:space:]]*"[^"]+' "$ctx/reply.sse"
)

# ADR 0043, no model needed: a 403 is the refusal, a 404 for an unknown model means the caller got through.
t_model_runner_lets_only_allowed_compose_projects_in_without_a_key() (
  [[ ${NOODLE_E2E_EXTERNAL:-0} == 1 || -n ${E2E_SOCKET:-} ]] && skip "changing model access needs an isolated Noodle home"
  local ctx base api="curl -sf --max-time 30 --unix-socket $SOCK http://localhost/noodle"
  ctx=$(mkctx)
  local dc=("$DOCKER" compose -p e2e-dmr-plain -f "$ctx/compose.yaml")
  trap '"${dc[@]}" down -t 1 >/dev/null 2>&1 || true; d rm -f e2e-dmr-joined e2e-dmr-stranger e2e-dmr-asked >/dev/null 2>&1 || true' EXIT
  base=$($api/model-runner/connection | python3 -c 'import json,sys; print(json.load(sys.stdin)["host"])')
  cat >"$ctx/compose.yaml" <<YAML
services:
  web:
    image: $IMG
    command: sleep 600
    extra_hosts: ["model-runner.docker.internal:host-gateway"]
  inside:
    image: $IMG
    command: sleep 600
    networks: [closed]
networks:
  closed: {internal: true}
YAML
  # ask CONTAINER URL STATUS [TEXT]
  ask() {
    d exec "$1" wget -SO- -T 10 --post-data '{"model":"nobody/has-this","messages":[]}' "$2" >"$ctx/reply" 2>&1 || true
    grep -q " $3 " "$ctx/reply" || { echo "wanted $3 from $2 in $1:"; cat "$ctx/reply"; return 1; }
  }
  choose() {
    $api/models/projects | python3 -c 'import json,sys; p=[p for p in json.load(sys.stdin) if p["name"]=="e2e-dmr-plain"][0]; print(json.dumps({"name":p["name"],"folder":p["folder"],"allowed":sys.argv[1]=="yes"}))' "$1" >"$ctx/choice"
    $api/models/projects -X POST -H 'Content-Type: application/json' -d "@$ctx/choice" >/dev/null
  }
  local plain=http://model-runner.docker.internal/engines/llama.cpp/v1/chat/completions
  "${dc[@]}" up -d >/dev/null 2>&1
  ask e2e-dmr-plain-web-1 "$plain" 403
  choose yes
  ask e2e-dmr-plain-web-1 "$plain" 404
  ask e2e-dmr-plain-web-1 http://model-runner.docker.internal:12434/engines/v1/chat/completions 404
  # Only the model API answers there, and only for asking.
  ask e2e-dmr-plain-web-1 http://model-runner.docker.internal/models/create 403
  ! d exec e2e-dmr-plain-web-1 wget -qO- -T 5 http://model-runner.docker.internal:8080/ || { echo 'another port answered'; exit 1; }
  # A container of no project, though it sits on the project's network, and one on the VM's own network.
  d run -d --name e2e-dmr-stranger --network e2e-dmr-plain_default "$IMG" sleep 600 >/dev/null
  ask e2e-dmr-stranger "$plain" 403
  d run --rm --network host "$IMG" wget -SO- -T 10 --post-data '{}' "http://192.0.2.80/engines/v1/chat/completions" >"$ctx/host" 2>&1 || true
  grep -q ' 403 ' "$ctx/host" || { cat "$ctx/host"; exit 1; }
  # An internal network, where the agent sandbox lives, has no way there.
  ! d exec e2e-dmr-plain-inside-1 wget -SO- -T 5 "$plain" >"$ctx/inside" 2>&1 || { cat "$ctx/inside"; exit 1; }
  ! grep -q HTTP/ "$ctx/inside" || { cat "$ctx/inside"; exit 1; }
  # Sharing the allowed container's network shares its address: then nobody there gets in, until it is gone.
  d run -d --name e2e-dmr-joined --network container:e2e-dmr-plain-web-1 "$IMG" sleep 600 >/dev/null
  ask e2e-dmr-joined "$plain" 403
  d rm -f e2e-dmr-joined >/dev/null
  ask e2e-dmr-plain-web-1 "$plain" 404
  # Taken back while the container runs: the next request is refused, with the key too.
  ask e2e-dmr-plain-web-1 "$base/v1/chat/completions" 404
  choose no
  ask e2e-dmr-plain-web-1 "$plain" 403
  ask e2e-dmr-plain-web-1 "$base/v1/chat/completions" 403
  ask e2e-dmr-stranger "$base/v1/chat/completions" 404
  # Joined before a rename, still found after it. A project that holds the key, as models: gives it, needs no click.
  choose yes
  d run -d --name e2e-dmr-joined --network container:e2e-dmr-plain-web-1 "$IMG" sleep 600 >/dev/null
  d rename e2e-dmr-plain-web-1 e2e-dmr-plain-renamed
  ask e2e-dmr-joined "$plain" 403
  d run -d --name e2e-dmr-asked -e "LLM_URL=$base/v1/" --label com.docker.compose.project=e2e-dmr-asked "$IMG" sleep 600 >/dev/null
  ask e2e-dmr-asked "$plain" 404
)

t_compose_says_why_a_model_could_not_be_pulled() (
  model_runner_prepare_plugin || exit 1
  local ctx status=0
  ctx=$(mkctx)
  # Noodle's own start of Compose, which writes and uses the script that keeps its error output open.
  cp "$ROOT/build/tools/cli-plugins/docker-compose" "$NOODLE_HOME/tools/cli-plugins/docker-compose"
  rm -f "$DOCKER_CONFIG/cli-plugins/docker-compose"
  sed 's/docker-model/docker-compose/g' "$DOCKER_CONFIG/cli-plugins/docker-model" >"$DOCKER_CONFIG/cli-plugins/docker-compose"
  chmod 755 "$DOCKER_CONFIG/cli-plugins/docker-compose"
  printf 'services:\n  app:\n    image: %s\n    models: [llm]\nmodels:\n  llm:\n    model: not a model\n' "$IMG" >"$ctx/compose.yaml"
  d compose -p e2e-dmr-missing -f "$ctx/compose.yaml" up -d >"$ctx/up.out" 2>&1 || status=$?
  d model pull 'not a model' >"$ctx/pull.out" 2>&1 || true
  [ "$status" != 0 ] || { echo 'compose up did not fail'; exit 1; }
  [ -n "$(tail -1 "$ctx/pull.out")" ] || { echo 'docker model pull said nothing'; exit 1; }
  grep -qF "$(tail -1 "$ctx/pull.out")" "$ctx/up.out" || { echo 'compose up said:'; cat "$ctx/up.out"; echo 'docker model pull said:'; cat "$ctx/pull.out"; exit 1; }
)
