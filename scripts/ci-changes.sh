#!/usr/bin/env bash
# Which CI jobs a change needs. Prints `engine=true|false` and `app=true|false` (for $GITHUB_OUTPUT).
# Usage: scripts/ci-changes.sh <base-commit>. An unknown or missing base runs everything.
set -euo pipefail
base=${1:-}
if [[ -z $base || $base =~ ^0+$ ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  echo engine=true
  echo app=true
  exit 0
fi
files=$(git diff --name-only "$base" HEAD)
changed() { if grep -qE "$1" <<<"$files"; then echo true; else echo false; fi; }
# The app links the root package, so engine sources and manifests count for it too.
echo "engine=$(changed '^(Sources/|tests/|guest/|scripts/|Package\.|justfile|engine\.just|mise\.toml|\.github/workflows/ci\.yml)')"
echo "app=$(changed '^(app/|Sources/|Package\.|justfile|\.github/workflows/ci\.yml)')"
