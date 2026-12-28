#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086,SC2154
# E2E checks: `noodle try`, against a second noodled that stands in for the engine a person uses now. Sourced by tests/e2e.sh.

try_noodle() { PATH="$(dirname "$DOCKER"):$PATH" timeout -k 5 200 "${NOODLE_BIN:-$ROOT/.build/release/noodle}" try "$@"; }

try_project() {
  local c=$1 port=$2
  mkdir -p "$c/shop/data"; echo mine >"$c/shop/data/who"
  cat >"$c/shop/compose.yaml" <<YML
name: shop
services:
  web:
    image: $IMG
    container_name: shop-web
    command: ["sh", "-c", "echo trial > /data/who; sleep 300"]
    ports: ["$port:8080"]
    volumes: ["./data:/data", "kept:/kept"]
    healthcheck: {test: ["CMD", "test", "-f", "/data/who"], interval: 1s, retries: 5}
  job:
    image: $IMG
    command: ["true"]
  picky:
    image: $IMG
    depends_on: [web]
    command: ["sh", "-c", "echo cannot start here; exit \${PICKY:-0}"]
volumes: {kept: {}}
YML
}

try_leaves_nothing() {
  local docker=(timeout -k 5 20 "$DOCKER")
  eq "$("${docker[@]}" ps -aq --filter label=com.docker.compose.project | wc -l | tr -d ' ')" "$1"
  eq "$("${docker[@]}" volume ls -q | grep -c '^noodle-try-' || true)" 0
  eq "$("${docker[@]}" network ls --format '{{.Name}}' | grep -c '^noodle-try-' || true)" 0
  eq "$(ls "$NOODLE_HOME/try" 2>/dev/null | wc -l | tr -d ' ')" 0
}

t_try_reports_each_service_and_leaves_the_project_alone() {
  [ -x "$ROOT/build/tools/cli-plugins/docker-compose" ] || { echo "compose plugin required (scripts/fetch-tools.sh)"; return 1; }
  local c p out code; c=$(mkctx); p=$(port 131); try_project "$c" "$p"
  local docker=(timeout -k 5 60 "$DOCKER")
  # The project itself runs here, with its container name and its port taken. The copy must not mind.
  (cd "$c/shop" && "${docker[@]}" compose up -d) >/dev/null 2>&1
  local web; web=$("${docker[@]}" inspect -f '{{.Id}} {{.State.StartedAt}}' shop-web)
  echo mine >"$c/shop/data/who"
  code=0; out=$(try_noodle "$c/shop" --yes 2>&1) || code=$?
  eq "$code" 0; has "$out" "nothing to compare"; has "$out" "healthy"; has "$out" "finished"
  code=0; out=$(PICKY=3 try_noodle "$c/shop" --yes 2>&1) || code=$?
  eq "$code" 1; has "$out" "exited with 3"; has "$out" "cannot start here"
  eq "$(cat "$c/shop/data/who")" mine
  eq "$("${docker[@]}" inspect -f '{{.Id}} {{.State.StartedAt}}' shop-web)" "$web"
  # Interrupted halfway, it still cleans up.
  code=0; PATH="$(dirname "$DOCKER"):$PATH" timeout -s INT -k 60 3 "${NOODLE_BIN:-$ROOT/.build/release/noodle}" try "$c/shop" --yes >/dev/null 2>&1 || code=$?
  eq "$code" 124   # timeout's own code: the run was still going when it was interrupted
  try_leaves_nothing 3
  (cd "$c/shop" && "${docker[@]}" compose down -v -t 1) >/dev/null 2>&1
}

t_try_keeps_links_and_missing_images_from_doing_harm() {
  [ -x "$ROOT/build/tools/cli-plugins/docker-compose" ] || { echo "compose plugin required (scripts/fetch-tools.sh)"; return 1; }
  local c out code; c=$(mkctx); mkdir -p "$c/shop" "$c/real"; echo mine >"$c/real/who"; ln -s "$c/real" "$c/shop/linked"
  cat >"$c/shop/compose.yaml" <<YML
services:
  writer:
    image: $IMG
    command: ["sh", "-c", "echo trial > /data/who || exit 4"]
    volumes: ["./linked:/data"]
  gone: {image: "127.0.0.1:1/not-there:1"}
  beside: {image: "$IMG", command: ["true"], network_mode: "service:gone"}
  fine: {image: "$IMG", command: ["true"], links: [gone]}
YML
  code=0; out=$(try_noodle "$c/shop" --yes --json 2>/dev/null) || code=$?
  eq "$code" 1
  eq "$(jq -r '[.services[] | .service + "=" + .result] | sort | join(" ")' <<<"$out")" "beside=failed fine=works gone=failed writer=unclear"
  eq "$(cat "$c/real/who")" mine
  try_leaves_nothing 0
}

t_try_compares_with_the_engine_the_project_runs_on() {
  . "$SCRIPT_DIR/e2e/import-from-another-engine.sh"
  imp_up
  local c p out code; c=$(mkctx); p=$(port 132); try_project "$c" "$p"
  (cd "$c/shop" && sd compose up -d) >/dev/null 2>&1
  code=0; out=$(PICKY=3 try_noodle "$c/shop" --yes --from "unix://$IMP_SOCK" --json 2>/dev/null) || code=$?
  eq "$code" 1
  eq "$(jq -r '[.services[] | .service + "=" + .result] | join(" ")' <<<"$out")" "job=same picky=failed web=same"
  eq "$(sd ps -q --filter name=shop-web | wc -l | tr -d ' ')" 1
  try_leaves_nothing 0
}
