#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: one Compose stack per git worktree (ADR 0034). Sourced by tests/e2e.sh; do not run directly.

# the noodle CLI talks to the suite's daemon through NOODLE_HOME
wt_noodle() { PATH="$(dirname "$DOCKER"):$PATH" timeout -k 5 60 "${NOODLE_BIN:-$ROOT/.build/release/noodle}" "$@"; }

# A repository with one compose file (fixed project name and pinned host port) and two worktrees of it.
wt_repo() {
  local c=$1 port=$2
  git init -q -b main "$c/shop"
  cat >"$c/shop/compose.yaml" <<YML
name: shop
services:
  web:
    image: $IMG
    command: ["sh", "-c", "while :; do cat /data/who | nc -l -p 8080; done"]
    ports: ["$port:8080"]
    volumes: ["data:/data"]
volumes:
  data:
YML
  echo .env >"$c/shop/.gitignore"
  git -C "$c/shop" add -A
  git -C "$c/shop" -c user.name=e2e -c user.email=e2e@localhost commit -qm compose
  git -C "$c/shop" worktree add -q -b feature-a "$c/wt-a"
  git -C "$c/shop" worktree add -q -b feature-b "$c/wt-b"
}

t_worktree_stacks_run_the_same_compose_file_side_by_side() {
  [ -x "$ROOT/build/tools/cli-plugins/docker-compose" ] || { echo "compose plugin required (scripts/fetch-tools.sh)"; return 1; }
  local c p; c=$(mkctx); p=$(port 130)
  local docker=(timeout -k 5 30 "$DOCKER")
  wt_repo "$c" "$p"
  local t
  for t in a b; do
    (cd "$c/wt-$t" && wt_noodle stacks isolate) >/dev/null
    grep -q "^COMPOSE_PROJECT_NAME=shop-wt-$t " "$c/wt-$t/.env"
    eq "$(git -C "$c/wt-$t" status --porcelain)" ""
  done

  # Without the port opt-in the pinned port is never moved: the second stack fails as on Docker.
  (cd "$c/wt-a" && "${docker[@]}" compose up -d) >/dev/null 2>&1
  local refused; if refused=$(cd "$c/wt-b" && "${docker[@]}" compose up -d 2>&1); then echo "second stack took a held port"; return 1; fi
  has "$refused" "port is already allocated"
  (cd "$c/wt-a" && wt_noodle stacks down --volumes) >/dev/null 2>&1
  (cd "$c/wt-b" && wt_noodle stacks down --volumes) >/dev/null 2>&1

  (cd "$c/wt-a" && wt_noodle stacks isolate --remap-ports) >/dev/null
  (cd "$c/wt-a" && "${docker[@]}" compose up -d) >/dev/null 2>&1 & local up_a=$!
  (cd "$c/wt-b" && "${docker[@]}" compose up -d) >/dev/null 2>&1 & local up_b=$!
  wait $up_a; wait $up_b
  for t in a b; do (cd "$c/wt-$t" && "${docker[@]}" compose exec -T web sh -c "echo $t >/data/who"); done

  local at_a at_b
  at_a=$(cd "$c/wt-a" && "${docker[@]}" compose port web 8080); at_a=${at_a##*:}
  at_b=$(cd "$c/wt-b" && "${docker[@]}" compose port web 8080); at_b=${at_b##*:}
  [ "$at_a" != "$at_b" ] || { echo "both stacks report port $at_a"; return 1; }
  [ "$at_a" = "$p" ] || [ "$at_b" = "$p" ] || { echo "neither stack kept the pinned port: $at_a $at_b"; return 1; }
  # nc answers once per connection; the retry covers the gap while it restarts and the old empty-file answer.
  wt_answers() { [ "$(nc -w 2 127.0.0.1 "$1" </dev/null)" = "$2" ]; }
  wait_for 15 wt_answers "$at_a" a
  wait_for 15 wt_answers "$at_b" b

  local listed; listed=$(wt_noodle stacks)
  has "$listed" "feature-a (worktree wt-a)"
  has "$listed" "feature-b (worktree wt-b)"
  has "$listed" "http://localhost:$at_a"
  has "$listed" "http://localhost:$at_b"
  has "$listed" "($p was taken)"

  # One command removes one worktree's stack and leaves the other serving.
  (cd "$c/wt-a" && wt_noodle stacks down --volumes) >/dev/null 2>&1
  eq "$("${docker[@]}" ps -aq --filter label=com.docker.compose.project=shop-wt-a)" ""
  eq "$("${docker[@]}" volume ls -q --filter label=com.docker.compose.project=shop-wt-a)" ""
  wait_for 15 wt_answers "$at_b" b

  # A deleted worktree's stack is still torn down, by its old path.
  rm -rf "$c/wt-b"
  wt_noodle stacks down "$c/wt-b" --volumes >/dev/null 2>&1
  eq "$("${docker[@]}" ps -aq --filter label=com.docker.compose.project=shop-wt-b)" ""
  eq "$("${docker[@]}" volume ls -q --filter label=com.docker.compose.project=shop-wt-b)" ""
  eq "$("${docker[@]}" network ls -q --filter label=com.docker.compose.project=shop-wt-b)" ""
}
