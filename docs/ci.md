# CI

`.github/workflows/ci.yml` checks the engine and app on every push to `main` and every pull request.
`website.yml` builds the site when `website/` changes.

## Jobs

| Job | Recipe | Runs on | Runs when | Time |
|---|---|---|---|---|
| Release checks | `just ci-release-checks` | hosted | always, first | seconds |
| Engine: build and tests | `just ci-engine` | hosted | engine, guest, scripts or manifests changed | minutes (`--no-parallel` on three cores) |
| App: tests | `just ci-app` | hosted | app, engine sources or manifests changed | minutes; every app test except the render suites |
| App: rendered pages | `just ci-app-render` | Noodle runner | as App: tests | under a minute (six test processes, `scripts/test-app-shards.sh`) |
| Engine: VM end to end | `just ci-e2e <base>` | Noodle runner | `scripts/e2e-select.sh` picks any e2e area | one area: minutes; everything: about 25 minutes |

Release checks verify the third-party notices, scan the source export for secrets with gitleaks and check the
export contracts. The job also runs `scripts/ci-changes.sh`, which decides from the changed files which other
jobs are needed, so a docs-only change finishes in seconds.

`scripts/e2e-select.sh <base>` maps changed paths to e2e areas (`tests/e2e/<area>.sh`) with a table of path
patterns: `HostShares` or `fspoke.zig` to `mounts-and-volumes`, `stream.zig` or `bpf.zig` to `exec` and
`security-and-limits`, `NoodleModels` to `model-workloads`, and so on. A path no rule matches, shared plumbing
(containers, guest client, VM, API core) or `docs/architecture/protocol.md` runs every area. Docs, the app and
unit tests run none. `scripts/e2e-select.sh --check` verifies the table names real areas.

Every job is one `just` recipe, so `just ci-engine` on a Mac runs exactly what CI runs.

## Runners

Release checks, engine and app tests run on GitHub's hosted `macos-26` (arm64) runners, which are free for a
public repository. Build folders come from `actions/cache`: SwiftPM keyed on the manifests, `Package.resolved`
and `mise.toml`, Zig's cache keyed on `mise.toml` and `guest/`, and e2fsprogs.

The render suites and the VM suites cannot run there: text recognition returns nothing on a hosted runner, and
hosted runners cannot boot Linux guests through Virtualization.framework. Those two jobs run only when the
repository variable `NOODLE_RUNNER` is `on`, on a Mac with Noodle's own runners
(`noodle runners add <owner>/<repo> --macos`). Pull requests from forks never run them, so a stranger's code never
runs on that Mac.

GitHub's hosted Macs run an older Xcode and have three cores. To run the engine and app tests on the Noodle
runner instead, set the repository variable `NOODLE_HOSTED_JOBS` to `noodle` (with `NOODLE_RUNNER` `on`):
`gh variable set NOODLE_HOSTED_JOBS --body noodle`. Delete the variable to go back to hosted runners. Fork pull
requests always stay on hosted runners.

On the Noodle runner (`.github/actions/setup`):

- Build folders persist in `~/.noodle/ci-cache/<owner>-<repo>/` (engine, app, e2fsprogs, kernel), so a run
  rebuilds only what changed. The guest kernel rebuilds only when its key changes. The cache is per repository,
  not per runner, so register one Noodle runner per Mac.
- The E2E job builds under the engine folder's lock, then runs the e2e areas without it.
- The render job waits for the VM lock E2E holds (`/tmp/noodle-vm.lock`), then runs alone under `build-queue`.
  The E2E job runs the release gate's build and e2e steps, which take the build-queue slots and the VM lock
  themselves.

## Rerun or debug

- Rerun only the failed jobs: `gh run rerun <run-id> --failed`.
- A stuck build folder on the Noodle runner: delete `~/.noodle/ci-cache/<owner>-<repo>/<engine|app|kernel>`; the
  next run rebuilds it.
- An E2E failure: the job prints `build/gate/summary.txt` and the step logs.
- Reproduce a job locally: run its recipe from the table.
