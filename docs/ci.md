# CI

`.github/workflows/ci.yml` checks the engine and app on every push to `main` and every pull request.
`website.yml` builds the site when `website/` changes.

## Local feedback

Run `build-queue just test-data` for database drivers, policy, imports and app screens with fixtures.
When editing one side, run `build-queue just test-data-core` for the library or
`build-queue just test-data-app` for the app, including database renders. Each builds before testing.
Use `build-queue just test-app` for the complete app run. Each group reports when it finishes, and
the command waits for all groups before returning. Only a full run covers unrelated screens.
For a source export or release note change, start with `build-queue just ci-release-checks`.

## Jobs

| Job | Recipe | Runs on | Runs when | Time |
|---|---|---|---|---|
| Release checks | `just ci-release-checks` | hosted by default, optional Noodle runner on main | always, first | seconds |
| Engine: build and tests | `just ci-engine` | hosted | engine, guest, BuildKit adapter, scripts, manifests or the shared job setup changed | minutes (`--no-parallel` on the hosted three cores) |
| App: tests | `just ci-app` | hosted | app, its test runner, engine sources, manifests or the shared job setup changed, and the render job will not run | minutes; every app test except the render suites |
| App: rendered pages | `just ci-app-render` | Noodle runner | app, its test runner, engine sources, manifests or the shared job setup changed | varies with load, the render suites and every other app test (six test processes, `scripts/test-app-shards.sh`) |
| Engine: VM end to end | `just ci-e2e <base>` | Noodle runner | `scripts/e2e-select.sh` picks any e2e area | one area: minutes; everything: about 25 minutes |

Release checks compare Git blobs against the complete source manifest and run Gitleaks on the tree and the commits introduced by the change. Website-only changes follow the same checks. A missing scanner stops the job. The independent export checks cover notices, licences, links, local files and hashes. The job also runs `scripts/ci-changes.sh`, which decides from the changed files which other
jobs are needed, so documentation changes can skip unrelated builds.

A pull request is compared with its base. A push to `main` is compared with the last successful `ci` push run
that the new commit contains and whose VM job ran (`scripts/ci-base.sh`), so a change from a red, cancelled or
partly skipped run is checked again until a run passes. When there is no such run, every job runs. When the runs
cannot be read, the job fails: rerun it.

On a push, the secret scan reads every commit since that run, or the whole history when there is none. The link
and file path policy reads only the pushed commits, so removing a bad file is enough to pass again.

A secret stays in the scanned history after the file is fixed, and the run stays red. Revoke the secret first.
Then, only for a revoked secret or a false positive, add the commit that holds it to `.gitleaks.toml` and push:

```toml
[[allowlists]]
description = "Why this commit is safe to skip"
commits = ["<full commit hash>"]
```

A false positive that is still in the files needs a `paths` or `regexes` entry instead, like the ones already there.

`scripts/e2e-select.sh <base>` maps changed paths to e2e areas (`tests/e2e/<area>.sh`) with a table of path
patterns: `HostShares` or `fspoke.zig` to `mounts-and-volumes`, `stream.zig` or `bpf.zig` to `exec` and
`security-and-limits`, `NoodleModels` to `model-workloads`, and so on. A path no rule matches, shared plumbing
(containers, guest client, VM, API core), `.github/workflows/ci.yml`, `.github/actions/` or `docs/architecture/protocol.md` runs every area. Other docs, the app and
unit tests run none. `scripts/e2e-select.sh --check` verifies the table names real areas.

**The machine and recovery suites never run in CI**, whatever changed: neither do the other standalone VM suites
(`migrate-disk`, `disk-repair`, `supervisor-kill`, `disk-reclaim`, `image-autoprune`). CI runs only the gate's
`vm-build` and `vm-e2e` steps. These suites run only in the local release gate (`just gate`), so a green CI run says
nothing about `tests/machines.sh` or `tests/recovery.sh`. Run the gate, or `STEPS=vm-recovery just gate`, after
changing what they cover.

Every job is one `just` recipe, so `just ci-engine` on a Mac runs exactly what CI runs.

## Runners

Release checks, engine and app tests default to GitHub's hosted `macos-26` (arm64) runners, which are free for a
public repository. Build folders come from `actions/cache`: SwiftPM keyed on the manifests, `Package.resolved`
and `mise.toml`, Zig's cache keyed on `mise.toml` and `guest/`, and e2fsprogs.

The render suites and the VM suites cannot run there: text recognition returns nothing on a hosted runner, and
hosted runners cannot boot Linux guests through Virtualization.framework. Those two jobs run only when the
repository variable `NOODLE_RUNNER` is `on`, on a Mac with Noodle's own runners
(`noodle runners add <owner>/<repo> --macos`). Pull requests from forks never run them, so a stranger's code never
runs on that Mac.

GitHub's hosted Macs run an older Xcode and have three cores. To run the engine and app tests on the Noodle
runner instead, set the repository variable `NOODLE_HOSTED_JOBS` to `noodle` (with `NOODLE_RUNNER` `on`):
`gh variable set NOODLE_HOSTED_JOBS --body noodle`. With both settings enabled, pushes to `main` also run
release checks on the Noodle Mac. Release checks for all pull requests stay on GitHub's Macs.
Delete the variable to go back to hosted runners. Fork pull requests always stay on hosted runners.

On the Noodle runner (`.github/actions/setup`):

- Jobs build in `~/.noodle/ci-cache/<owner>-<repo>/src`, not in the job's own folder. That folder has a new
  path on every run and a fresh checkout has new file times, and either one makes SwiftPM compile everything
  again. The setup action copies in only the files whose content changed and leaves `.build`, `app/.build` and
  `build/` (tools, kernel, pulled test images) alone, so a run rebuilds only what changed. Zig's cache is in
  `zig/` beside it. The guest kernel rebuilds only when its key changes. The folder is per repository, not per
  runner, so register one Noodle runner per Mac.
- Engine tests run in parallel there; `--no-parallel` is for the hosted runners' three cores.
- The E2E job builds under the engine folder's lock, then runs the e2e areas without it.
- The render job waits for the VM lock E2E holds (`/tmp/noodle-vm.lock`), then runs alone under `build-queue`.
  The E2E job runs the release gate's build and e2e steps, which take the build-queue slots and the VM lock
  themselves.

## Rerun or debug

- Rerun only the failed jobs: `gh run rerun <run-id> --failed`.
- A stuck build folder on the Noodle runner: delete `.build` or `app/.build` in `~/.noodle/ci-cache/<owner>-<repo>/src`; the
  next run rebuilds it.
- An E2E failure: the job prints `build/gate/summary.txt` and the step logs.
- Reproduce a job locally: run its recipe from the table.

## Maintainer releases

Run `just publish` to print the plan for the current app version. It makes no network requests or changes. The existing `just release` recipes still run individual packaging steps.

Start from a full, clean checkout of main with the reviewed version and build in the app plist, matching release notes, website links, release date and source manifest. Commit those inputs first. Use a GitHub no-reply email. Confirm the signing identity, the notary Keychain profile, the private update key path in `NOODLE_UPDATE_KEY_FILE`, GitHub and Cloudflare access, Homebrew, Bun, Node, Wrangler and the required runners. Keep signing material outside Git. The source and tap pushes need write access to the intended repositories.

With approval to publish that version, run the following once from the repository root.

```sh
just publish --publish
```

The command checks origin and the outgoing history, runs the full release gate, signs and notarizes the app and installer, then pins the Homebrew checksum, signed feed and source manifest in a commit. It pushes main and the matching tag together, waits for both GitHub workflows at that commit and verifies the remote refs before creating the release.

The remaining steps compare all four published assets with local files, download the DMG and ZIP anonymously, audit and update the tap, then build and deploy the website from the pinned commit. The site build uses the committed skill snapshot. Verification checks the live feed, homepage and release marker.

Keep the release files until verification finishes. After the pin commit, rerun the same command to continue a partially published release. A changed tag, conflicting assets or newer deployment stops the run. Review any partial local edits before retrying a failure that occurred before the pin commit. Never replace an already released version. Smoke-test the installed app and the upgrade from the previous release separately.
