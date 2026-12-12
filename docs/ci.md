# CI

`.github/workflows/ci.yml` checks the engine and app on every push to `main` and every pull request.
`website.yml` builds the site when `website/` changes.

## Jobs

| Job | Recipe | Runs when | Time on the Noodle runner |
|---|---|---|---|
| Release checks | `just ci-release-checks` | always, first | seconds |
| Engine: build and tests | `just ci-engine` | engine, guest, scripts or manifests changed | about 1-2 minutes |
| App: tests | `just ci-app` | app, engine sources or manifests changed | under a minute (six test processes, `scripts/test-app-shards.sh`) |

Release checks verify the third-party notices, scan the source export for secrets with gitleaks and check the
export contracts. The job also runs `scripts/ci-changes.sh`, which decides from the changed files whether the
other two jobs are needed, so a docs-only change finishes in seconds.

Every job is one `just` recipe, so `just ci-engine` on a Mac runs exactly what CI runs.

## Runners

GitHub's hosted macOS runners by default. With the repository variable `NOODLE_RUNNER` set to `on`, jobs run on
a Mac with Noodle's own runners (`noodle runners add <owner>/<repo> --macos`). Pull requests from forks always
use hosted runners, so a stranger's code never runs on that Mac.

On the Noodle runner (`.github/actions/setup`):

- Build folders persist in `~/.noodle/ci-cache/<owner>-<repo>/` (engine, app, e2fsprogs), so a run rebuilds only
  what changed. A lock per folder keeps two runs from building in one at once.
- Test steps wait for the VM lock E2E holds (`/tmp/noodle-vm.lock`), then run alone under `build-queue`. Timing
  tests miss their deadlines when the Mac is busy with other work.

On hosted runners the build folders come from `actions/cache`, the app is built but its render tests are skipped
(text recognition returns nothing there), and engine tests run with `--no-parallel` on three cores.

## Not in CI

The VM suites (`just test-vm`, `tests/e2e.sh`) boot Linux guests through Virtualization.framework, which hosted
runners cannot do. Run them on a Mac before changing the daemon, the VM or NoodleGuest.

## Rerun or debug

- Rerun only the failed jobs: `gh run rerun <run-id> --failed`.
- A stuck build folder on the Noodle runner: delete `~/.noodle/ci-cache/<owner>-<repo>/<engine|app>`; the next
  run rebuilds it.
- Reproduce a job locally: run its recipe from the table.
