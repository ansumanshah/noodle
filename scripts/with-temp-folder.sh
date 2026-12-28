#!/usr/bin/env bash
# Runs a command with a temp folder of its own (TMPDIR) and removes the folder afterwards, also when the run is stopped
# by Ctrl-C, a closed terminal or kill. After kill -9 the folder stays; scripts/clean-test-homes.sh finds it.
# Swift programs do not follow TMPDIR: Foundation asks the system. The Swift tests have testFolder in TestSupport.swift.
set -uo pipefail
[[ $# -gt 0 ]] || { echo "usage: $0 COMMAND [ARGUMENT...]" >&2; exit 2; }
folder=$(mktemp -d /private/tmp/noodle-temp.XXXXXX) || exit 1
child=

remove() {
  # A command may leave a folder nobody can write to.
  rm -rf -- "$folder" 2>/dev/null || { chmod -R u+rwX "$folder" 2>/dev/null; rm -rf -- "$folder"; }
}
stop() {
  trap '' INT TERM HUP
  # The command and everything it started, so nothing writes into the folder while it goes.
  if [[ -n $child ]]; then
    kill -TERM -- "-$child" 2>/dev/null
    for _ in {1..50}; do kill -0 -- "-$child" 2>/dev/null || break; sleep 0.1; done
    kill -KILL -- "-$child" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  exit "$1"
}
trap remove EXIT
trap 'stop 130' INT
trap 'stop 143' TERM
trap 'stop 129' HUP

set -m  # a process group of its own for the command
TMPDIR=$folder "$@" </dev/null &
child=$!
set +m
wait "$child"
