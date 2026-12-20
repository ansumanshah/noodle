# shellcheck shell=bash
# Sourced by tests that start VMs. A VM's network address follows its disk path, macOS keeps each address for an hour, and
# about 250 fit: random home names used them up after two or three full runs, and then no new VM had a network.
# So `mktemp -d /tmp/noodle-<name>.XXXXXX` gives the first free .000001, .000002, … instead. mkdir is atomic.
mktemp() {
  local i dir
  case "$*" in
    -d\ */noodle-*.XXXXXX | -d\ */nm.XXXXXX)
      for ((i = 1; i < 1000; i++)); do
        dir=${2%XXXXXX}$(printf %06d "$i")
        mkdir -m 700 "$dir" 2>/dev/null && { echo "$dir"; return 0; }
      done ;;
  esac
  command mktemp "$@"
}
