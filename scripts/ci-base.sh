#!/usr/bin/env bash
# The diff base for a push: the head of the newest successful `ci` push run on this branch that HEAD contains, so
# commits from a red or cancelled run stay in the change until a run passes. Prints `sha=<commit>` (for $GITHUB_OUTPUT),
# empty when there is none or the lookup fails: the callers then check everything.
# Usage: scripts/ci-base.sh <branch>. Needs gh with GH_TOKEN (actions: read) and a full clone.
set -uo pipefail
head=$(git rev-parse HEAD) || exit 1
if ! runs=$(gh run list --workflow ci.yml --branch "${1:?branch}" --event push --status success --limit 100 \
  --json headSha --jq '.[].headSha'); then
  echo "ci-base: cannot list earlier runs: checking everything" >&2
  runs=
fi
base=
for sha in $runs; do
  # HEAD itself is left out: running a commit again must not compare it with itself and check nothing.
  [[ $sha != "$head" ]] && git merge-base --is-ancestor "$sha" HEAD 2>/dev/null && { base=$sha; break; }
done
[[ -n $base ]] && echo "ci-base: comparing with $base" >&2 || echo "ci-base: no earlier successful run: checking everything" >&2
echo "sha=$base"
