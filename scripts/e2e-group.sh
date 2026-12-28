#!/usr/bin/env bash
# Run one group of e2e areas from tests/e2e-groups.txt: scripts/e2e-group.sh <name> | --plan <name> | --check | --list
# E2E_SELECT="area ..." (from scripts/e2e-select.sh) runs only the group's areas in it: `all` or unset runs every one, empty none.
# E2E_RESULTS_STAMP names the result file build/e2e/results-<stamp>-<group>.tsv. --list prints each group with its VM count.
# --plan prints the areas a run would cover, nothing when the selection leaves none.
set -euo pipefail
cd "$(dirname "$0")/.."
groups=tests/e2e-groups.txt
# The scheduler limits concurrent groups. A single group must fit its budget too.
rows() {
  awk -v cap="${GATE_VMS:-0}" 'NF && $1 !~ /^#/ { if (cap > 0 && $2 > cap) $2 = cap; print }' "$groups"
}
case "${1:-}" in
  --list) rows | awk '{print $1, $2}'; exit 0 ;;
  --check)
    want=$(cd tests/e2e && ls *.sh | sed 's/\.sh$//' | grep -vx helpers | sort)
    have=$(rows | awk '{for (i = 4; i <= NF; i++) print $i}' | sort)
    if [ "$want" = "$have" ]; then echo "e2e groups: every area is in exactly one group"; exit 0; fi
    diff <(echo "$want") <(echo "$have") || true; echo "e2e groups: areas missing or duplicated" >&2; exit 1 ;;
  --plan) plan=1; shift ;;
  "") echo "usage: $0 <group>|--check|--list" >&2; exit 2 ;;
esac
line=$(rows | awk -v g="${1:-}" '$1 == g') || true
[ -n "$line" ] || { echo "unknown e2e group: $1" >&2; exit 2; }
jobs=$(echo "$line" | awk '{print $2}'); areas=$(echo "$line" | awk '{for (i = 4; i <= NF; i++) printf "%s ", $i}')
sel=$(echo "${E2E_SELECT-all}" | tr ' ' '\n')
if [ -z "$sel" ]; then areas=""
elif ! grep -qx all <<<"$sel"; then areas=$(tr ' ' '\n' <<<"$areas" | grep -xF "$sel" | tr '\n' ' ') || true; fi
if [ "${plan:-0}" = 1 ]; then echo "${areas% }"; exit 0; fi
[ -n "$areas" ] || { echo "e2e group $1: no selected areas"; exit 0; }
bin="$(swift build -c "${NOODLE_CONFIG:-release}" --show-bin-path)"
# Its own work folder and ports: groups run at the same time.
export E2E_BASE_DIR="$PWD/build/e2e/$1" E2E_PORT_BASE; E2E_PORT_BASE=$(awk '{print $3}' <<<"$line")
export E2E_RESULTS="$PWD/build/e2e/results-${E2E_RESULTS_STAMP:-$(date +%Y%m%d-%H%M%S)}-$1.tsv"
E2E_JOBS=$jobs E2E_ONLY_FILES="${areas% }" NOODLE_BIN_DIR="$bin" NOODLED="$bin/noodled" NOODLE_CLI="$bin/noodle" NOODLE_BIN="$bin/noodle" \
  exec tests/e2e.sh
