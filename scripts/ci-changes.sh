#!/usr/bin/env bash
# Which CI jobs a change needs. Prints `engine=`, `app=` and `e2e=` as true or false (for $GITHUB_OUTPUT).
# e2e is true when scripts/e2e-select.sh picks any area; the E2E job then runs only those areas.
# Usage: scripts/ci-changes.sh <base-commit>. An unknown or missing base runs everything.
set -euo pipefail
base=${1:-}
if [[ -z $base || $base =~ ^0+$ ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  echo engine=true
  echo app=true
  echo e2e=true
  exit 0
fi
files=$(git diff --no-renames --name-only "$base" HEAD)
changed() { if grep -qE "$1" <<<"$files"; then echo true; else echo false; fi; }
# The app links the root package, so engine sources and manifests count for it too.
# Every job sets itself up with .github/actions/, and the engine job runs the Go tests of the BuildKit adapter.
echo "engine=$(changed '^(Sources/|tests/|guest/|scripts/|tools/buildkit-adapter/|\.github/actions/|Package\.|justfile|engine\.just|mise\.toml|\.github/workflows/ci\.yml)')"
echo "app=$(changed '^(app/|Sources/|\.github/actions/|scripts/test-app-shards\.sh$|Package\.|justfile|\.github/workflows/ci\.yml)')"
# A failed or empty selection runs every area.
echo "e2e=$([ "$(scripts/e2e-select.sh "$base" 2>/dev/null)" = none ] && echo false || echo true)"
