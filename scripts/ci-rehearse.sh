#!/usr/bin/env bash
# Runs the hosted CI jobs (release checks, engine, app) on the exported public tree, the tree GitHub builds,
# so a file the export leaves out or a test that only passes here shows up before the push, not after.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dest=${CI_REHEARSE_DIR:-$root/build/ci-rehearse}
# Keep the build folders between rehearsals: a fresh export would otherwise compile everything again.
keep=$dest.keep
rm -rf "$keep" && mkdir -p "$keep/app"
[ -d "$dest/.build" ] && mv "$dest/.build" "$keep/.build"
[ -d "$dest/app/.build" ] && mv "$dest/app/.build" "$keep/app/.build"
rm -rf "$dest"
bash "$root/scripts/preview-source.sh" "$dest"
[ -d "$keep/.build" ] && mv "$keep/.build" "$dest/.build"
[ -d "$keep/app/.build" ] && mv "$keep/app/.build" "$dest/app/.build"
rm -rf "$keep"
cd "$dest"
# CI checks out a git tree; the export has none.
git init -q && git add -A && git -c user.name=ci -c user.email=ci@localhost -c core.hooksPath=/dev/null commit -qm export
export CI=true NOODLE_NO_ACTIVATE=1
just ci-release-checks
SWIFT_TEST_FLAGS=--no-parallel just ci-engine
just ci-app
echo "ci-rehearse: hosted jobs passed on the exported tree in $dest"
