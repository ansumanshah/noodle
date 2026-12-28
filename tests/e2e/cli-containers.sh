#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: containers without docker. Sourced by tests/e2e.sh; do not run directly.

# ======================================================================= checks: cli-containers
# One pass of `noodle container` through the real engine; docker only looks at the result.
noodle_cli() { timeout -k 5 "$TIMEOUT" "${NOODLE_BIN:-$ROOT/.build/release/noodle}" "$@"; }
t_noodle_container_run_exec_logs_and_rm() {
  noodle_cli container run "$IMG" --name e2e-cli --env GREETING=hi --port 8080 -- \
    sh -c 'echo "$GREETING from logs"; exec nc -lk -p 8080 -e cat' >"$WORK/cli-run.txt"
  has "$(cat "$WORK/cli-run.txt")" '8080/tcp at 127.0.0.1:'
  eq "$(d inspect -f '{{(index (index .HostConfig.PortBindings "8080/tcp") 0).HostIp}}' e2e-cli)" 127.0.0.1
  eq "$(echo fed | noodle_cli container exec e2e-cli -- cat)" fed
  eq "$(head -c 100000000 /dev/zero | noodle_cli container exec e2e-cli -- wc -c | tr -d ' ')" 100000000
  exit_is 5 noodle_cli container exec e2e-cli -- sh -c 'exit 5'
  has "$(noodle_cli container logs e2e-cli --tail 5)" 'hi from logs'
  has "$(noodle_cli container list)" e2e-cli
  fails noodle_cli container rm e2e-cli
  noodle_cli container rm e2e-cli --yes >/dev/null
  fails d inspect e2e-cli
}
t_noodle_container_run_removes_a_failed_start() {
  local rc=0
  noodle_cli container run "$IMG" --name e2e-cli-fail --port 80 -- false 2>"$WORK/cli-fail.txt" || rc=$?
  [ "$rc" != 0 ] || { echo "a failed start was reported as running"; return 1; }
  has "$(cat "$WORK/cli-fail.txt")" 'exited with code 1 before it was ready'
  fails d inspect e2e-cli-fail
}
t_noodle_container_run_stopped_early_leaves_nothing() {
  "${NOODLE_BIN:-$ROOT/.build/release/noodle}" container run "$IMG" --name e2e-cli-stop --port 80 -- sleep 600 >/dev/null 2>&1 &
  local pid=$! code=0
  for _ in $(seq 50); do d inspect e2e-cli-stop >/dev/null 2>&1 && break; sleep 0.1; done
  d inspect e2e-cli-stop >/dev/null
  kill -TERM "$pid"; wait "$pid" || code=$?
  eq "$code" 143
  fails d inspect e2e-cli-stop
}
t_noodle_database_reads_and_never_writes() {
  local name=e2e-cli-db rc=0
  noodle_cli container run "${E2E_POSTGRES_IMAGE:-postgres:17-alpine}" --name "$name" --env POSTGRES_PASSWORD=hunter2 --port 5432 >/dev/null
  wait_for 90 noodle_cli container exec "$name" -- pg_isready -h 127.0.0.1 -U postgres
  noodle_cli container exec "$name" -- psql -U postgres -c 'create table people (id int primary key); insert into people values (1), (2)' >/dev/null
  has "$(noodle_cli database list)" "$name  PostgreSQL"
  has "$(noodle_cli database tables "$name")" 'people.id: integer'
  has "$(noodle_cli database query "$name" 'select count(*) n from people' --json)" '"rows":[[2]]'
  noodle_cli database query "$name" 'delete from people' >"$WORK/cli-db.txt" 2>&1 || rc=$?
  [ "$rc" != 0 ] || { echo "a delete was accepted"; return 1; }
  eq "$(noodle_cli container exec "$name" -- psql -U postgres -tAc 'select count(*) from people')" 2
  ! noodle_cli database list --json | grep -q hunter2
  noodle_cli container rm "$name" --yes >/dev/null
}
