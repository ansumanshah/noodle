#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: moving Noodle's data folder with `noodle storage move`. Sourced by tests/e2e.sh; do not run directly.
# The check runs its own small daemon through the noodle CLI, with the stored location in a temp file
# (NOODLE_LOCATION_FILE), so the user's own data folder and the suite's daemon are never touched.

t_storage_move_keeps_containers_and_images() {
  [ "$EXTERNAL" = 1 ] && skip "needs a daemon of its own"
  local cli=${NOODLE_BIN:-$(dirname "${NOODLED:-$ROOT/.build/release/noodled}")/noodle}
  [ -x "$cli" ] || { echo "noodle CLI not built at $cli"; return 1; }
  SM_BASE=$(mktemp -d "${E2E_HOME_ROOT:-/tmp}/nmv.XXXXXX")
  # Paths are fixed now (cli is local and gone when the trap fires). The stop names this check's location file and an
  # empty NOODLE_HOME, so it can only reach this check's daemon, and it finishes before the folder is removed.
  # shellcheck disable=SC2064
  trap "NOODLE_HOME= NOODLE_LOCATION_FILE='$SM_BASE/data-folder' NOODLE_NO_LAUNCHCTL=1 '$cli' stop >/dev/null 2>&1; rm -rf '$SM_BASE'" EXIT
  local from=$SM_BASE/a to=$SM_BASE/b f seed=${E2E_IMAGE_CACHE:-$ROOT/build/e2e-cache}
  mkdir -p "$from/boot"
  for f in vmlinux initramfs.cpio.gz; do
    [ ! -f "$RES/$f" ] || { cp -c "$RES/$f" "$from/boot/$f" 2>/dev/null || cp "$RES/$f" "$from/boot/$f"; }
  done
  [ ! -f "$seed/READY" ] || "$SCRIPT_DIR/e2e-seed.sh" apply "$seed" "$from"
  printf '%s\n' "$from" >"$SM_BASE/data-folder"
  unset NOODLE_HOME
  # No LaunchAgent: the CLI starts noodled itself, next to it in the build folder.
  export NOODLE_LOCATION_FILE=$SM_BASE/data-folder NOODLE_NO_LAUNCHCTL=1 NOODLE_MEMORY_MIB=1024 NOODLE_CPUS=2 \
    NOODLE_HTTP_PORT=0 NOODLE_HTTPS_PORT=0 DOCKER_HOST=unix://$from/run/docker.sock
  "$cli" start >/dev/null || { cat "$from/noodled.log" 2>/dev/null | tail -5; return 1; }
  d image inspect "$IMG" >/dev/null 2>&1 || d pull -q "$IMG" >/dev/null
  d create --name e2e-moved "$IMG" echo moved-ok >/dev/null
  "$cli" storage move "$to" >"$WORK/storage-move.out" 2>&1 || { cat "$WORK/storage-move.out"; return 1; }
  [ ! -e "$from" ] || { echo "the old folder is still there"; return 1; }
  eq "$(cat "$SM_BASE/data-folder")" "$to"
  export DOCKER_HOST=unix://$to/run/docker.sock
  d image inspect "$IMG" >/dev/null || { echo "image missing after the move"; return 1; }
  eq "$(d ps -a --filter name=e2e-moved --format '{{.Names}}')" e2e-moved
  eq "$(d start -a e2e-moved)" moved-ok
  "$cli" storage show | grep -q "Data folder: $to" || { echo "storage show names another folder"; return 1; }
}
