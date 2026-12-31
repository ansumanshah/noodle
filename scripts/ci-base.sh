#!/usr/bin/env bash
# The diff base for a push: the head of the newest successful `ci` push run on this branch that HEAD contains and
# whose VM job ran, so commits from a red, cancelled or partly skipped run stay in the change until they are checked.
# Prints `sha=<commit>` (for $GITHUB_OUTPUT), empty when there is no such run: the callers then check everything.
# A failed lookup exits 1, so the job can be rerun instead of checking less than it should.
# Usage: scripts/ci-base.sh <branch>. Needs gh with GH_TOKEN (actions: read) and a full clone.
set -uo pipefail
head=$(git rev-parse HEAD) || exit 1
die() { echo "ci-base: cannot read earlier runs: rerun this job" >&2; exit 1; }
runs=$(gh run list --workflow ci.yml --branch "${1:?branch}" --event push --status success --limit 100 \
  --json databaseId,headSha --jq '.[] | "\(.databaseId) \(.headSha)"') || die
base=
while read -r id sha; do
  # HEAD itself is left out: running a commit again must not compare it with itself and check nothing.
  [[ -n $sha && $sha != "$head" ]] && git merge-base --is-ancestor "$sha" HEAD 2>/dev/null || continue
  vm=$(gh run view "$id" --json jobs --jq '.jobs[] | select(.name == "Engine: VM end to end") | .conclusion') || die
  [[ $vm == success ]] && { base=$sha; break; }
done <<<"$runs"
[[ -n $base ]] && echo "ci-base: comparing with $base" >&2 || echo "ci-base: no earlier successful run: checking everything" >&2
echo "sha=$base"
