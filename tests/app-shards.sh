#!/usr/bin/env bash
# Exercise the real shard filters without compiling the app or starting a window.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/noodle-app-shards.XXXXXX")
trap 'rm -rf "$work"' EXIT
cat >"$work/swift" <<'PY'
#!/usr/bin/env python3
import os, re, sys
args = sys.argv[1:]
if args[0] == 'build': sys.exit(0)
tests = ['RenderTests/PageRenderTests/' + case + '()' for case in
         ['shellRendersEveryRoute', 'shellRendersEveryRouteAtMinimumSize', 'shellRendersEveryRouteDark', 'pageIsNotBlank', 'overview']]
tests += ['DataTests/question()', 'RenderTests/DataRenderTests/chart()', 'NewRenderTests/page()', 'ToolServersRenderTests/page()']
for flag in ['--filter', '--skip']:
    if flag in args:
        pattern = re.compile(args[args.index(flag) + 1])
        tests = [name for name in tests if bool(pattern.search(name)) == (flag == '--filter')]
with open(os.environ['SEEN'], 'a') as output:
    for name in tests: print(name, file=output)
if not tests: sys.exit('No matching test')
print('Test run with', len(tests), 'tests passed')
if os.environ.get('FAIL_CHART') and 'RenderTests/DataRenderTests/chart()' in tests: sys.exit(1)
PY
chmod +x "$work/swift"
export PATH="$work:$PATH" SEEN="$work/seen" TMPDIR="$work"
bash "$root/scripts/test-app-shards.sh"
[[ $(wc -l <"$SEEN") -eq 9 && $(sort -u "$SEEN" | wc -l) -eq 9 ]] || { echo "FAIL: expected every test exactly once"; exit 1; }
if FAIL_CHART=1 bash "$root/scripts/test-app-shards.sh" >"$work/failure"; then
  echo "FAIL: a failing database chart must fail the app suite"
  exit 1
fi
# A change to the runner itself needs an app job in CI, even without Swift edits.
cat >"$work/git" <<'SH'
#!/bin/sh
case $1 in
    cat-file) exit 0 ;;
    diff) echo "$CHANGED" ;;
    ls-files) exit 0 ;;
    *) exit 1 ;;
esac
SH
chmod +x "$work/git"
needs() { # path, then the job lines it must give
  (cd "$root" && CHANGED=$1 bash scripts/ci-changes.sh base) >"$work/jobs"
  local line
  for line in "${@:2}"; do grep -qx "$line" "$work/jobs" || { echo "FAIL: a change to $1 must give $line"; exit 1; }; done
}
needs scripts/test-app-shards.sh app=true
# Every job uses the shared setup, and only the engine job runs the adapter's Go tests.
needs .github/actions/setup/action.yml engine=true app=true e2e=true
needs tools/buildkit-adapter/main.go engine=true app=false e2e=true
needs docs/ci.md engine=false app=false e2e=false
echo 'App test groups cover current and new suites once and propagate failures.'
