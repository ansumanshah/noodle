#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: shared helpers for the area files below. Sourced by tests/e2e.sh; do not run directly.

# Local registry:2 with htpasswd auth. No outside accounts. Sets REG (host:port), RUSER, RPASS.
RUSER=e2euser RPASS=e2e-pass-9x
authreg() { # port-offset
  local p dir; p=$(port "$1"); dir=$(mkbind)
  htpasswd -Bbn "$RUSER" "$RPASS" >"$dir/htpasswd" 2>/dev/null
  d run -d --name "e2e-areg$1" -p "$p:5000" -v "$dir:/auth:ro" -e REGISTRY_AUTH=htpasswd \
    -e REGISTRY_AUTH_HTPASSWD_REALM=e2e -e REGISTRY_AUTH_HTPASSWD_PATH=/auth/htpasswd registry:2 >/dev/null
  wait_for 30 curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$p/v2/"
  REG=127.0.0.1:$p
}

# Other checks count on $IMG being the ARM image alone.
drop_intel() {
  local id; id=$(d image inspect --platform linux/amd64 -f '{{.Id}}' "$IMG" 2>/dev/null) || return 0
  d rmi -f "$id" >/dev/null
}

count() { wc -l | tr -d ' '; }

names_of() { sort | tr '\n' ' '; }

parity_d() { timeout -k 5 40 "$DOCKER" "$@"; }

pg_d() { timeout -k 5 40 "$DOCKER" "$@"; }

# wait_until <timeout_seconds> [interval_seconds] <cmd...>
# Polls <cmd...> until it succeeds or <timeout_seconds> elapses (wall-clock deadline).
wait_until() {
  local timeout=$1 interval=0.2; shift
  case ${1:-} in
    [0-9]*|.[0-9]*) interval=$1; shift ;;
  esac
  local end=$((SECONDS + timeout))
  while :; do
    "$@" >/dev/null 2>&1 && return 0
    [ "$SECONDS" -ge "$end" ] && { echo "timed out after ${timeout}s waiting for: $*"; return 1; }
    sleep "$interval"
  done
}
