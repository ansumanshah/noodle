# ADR 0019: GitHub Actions runners on this Mac are single-use JIT runners driven by an on-demand CLI helper

Status: accepted

## Context

The target flow: install Noodle, sign in to GitHub, pick repos, change one line to `runs-on: [self-hosted, noodle]`, and the job runs on this Mac. Settings already has a GitHub sign-in that can save the token to git's credential helper. Runner registration needs the `repo` scope, which the "Also use for git clone and runners" option requests on the token page.

## Decision

Use GitHub's official runner with just-in-time (JIT) configs, one runner per job, started by an on-demand CLI helper. `POST /repos/{owner}/{repo}/actions/runners/generate-jitconfig` gives a single-use runner, using only standard GitHub pieces.

**Supervisor.** `noodle runners start` launches `noodle runners _watch`, following the same watcher pattern as `noodle kubernetes`. An exclusive file lock (`<root>/runners/helper.lock`) identifies a live helper, a stop marker ends it, and `stop` waits for the lock. While on, it polls each enabled repo every 10 seconds (one call per idle repo: the newest 20 runs, then their jobs), counts queued jobs per kind, subtracts runners already starting or idle, and starts the difference within a cap (Linux 2, macOS 1). Off means no process, no timer and no network. `noodled` has no GitHub code and no new timers.

**Token.** Read through `git credential fill` for github.com, passed only on a pipe, held in memory and sent only in the Authorization header. It never appears in arguments, logs, state files or error text. A 401 re-reads it, and three 401s in a row stop the helper with a message to sign in again. 403 and 429 back off (Retry-After or the rate-limit reset, else 60 seconds doubling to 15 minutes).

**Labels.** Linux runners carry `self-hosted, noodle, linux, arm64`. macOS runners carry `self-hosted, noodle-macos, macos, arm64, xcode-<major>`. A job is claimed only when its `runs-on` labels are a subset of one kind's labels and include `noodle` or `noodle-macos`. Plain `[self-hosted, noodle]` can never land on the Mac host, because the host runner does not carry the `noodle` label. Other self-hosted jobs are left alone.

**Linux jobs.** One container per job: `docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -e ACTIONS_RUNNER_INPUT_JITCONFIG ghcr.io/actions/actions-runner:<version> ./run.sh`. The JIT config goes in the environment, not argv, so it stays out of `ps`. The image is pinned by tag to the same runner version as the macOS pin. Each repo gets a cache volume (`noodle-runner-cache-<owner>_<repo>`) at `~/.cache` with `RUNNER_TOOL_CACHE` inside it, so downloads and `setup-*` tools survive between that repo's jobs, and `remove` deletes it. Jobs of one repo, including pull requests from forks, share it. This is not isolation: every Linux job also gets the Docker socket, so it can mount any volume, including another repo's cache.

**macOS jobs (opt-in per repo with `--macos`).** GitHub's osx-arm64 runner, pinned by version and SHA-256 in `RunnerPin` (`Sources/NoodleRunners/GitHubRunnersAPI.swift`, kept out of `ToolPins.swift` because it is not a Docker tool and `tests/tools.sh` ties that file to `fetch-tools.sh`). It is downloaded once to `<root>/runners`. Each job gets an APFS clone of the install as a fresh work folder and a clean environment (nothing the helper holds), runs as the user, and the folder is deleted afterwards. This is not a sandbox: a workflow can read and change anything the user can. Enable it only for repos you trust. The CLI says so when it is enabled.

**Awake.** While at least one runner is alive, the helper holds an `IOPMAssertion` of type PreventUserIdleSystemSleep named "Noodle: GitHub Actions job running", and holds nothing while idle. It is released when the last runner ends and dies with the process. `noodle runners status` and the app section say so. A laptop with its lid closed still sleeps unless it is on power with an external display. GitHub fails a job after a long loss of contact with its runner and does not rerun it automatically.

**Speed and recovery.**
- A repo with no runner of ours starts one on the first poll that sees its job. The two-poll confirmation applies only when one of ours might already have taken it.
- For 5 minutes after a job, one runner per repo and kind waits ready, so the next push starts in about 3 seconds.
- Toolchain folders in the home folder (`.bun`, `.cargo`, `.rustup`, `.npm`, `.gradle`, `.m2`, `.nuget`, `.deno`, `.local`) link into the cache volume, so setup steps find their tools installed.
- Three runners in a row that end within 30 seconds without a job pause that kind for 5 minutes and show the runner's last log line.
- Builds inside the job keep the guest's full memory, because the engine no longer shrinks a busy VM ([ADR 0021](0021-awake-memory-reclaim.md)).

**Stopping.** `stop` ends idle runners and cancels any job in progress, then removes containers and work folders. Every runner that ends, or fails to start, is also unregistered by id, so a container that dies before taking a job leaves no offline runner on GitHub. API reads bypass the URL cache, because GitHub sends `max-age=60`, which once delayed a queued job's runner by a minute.

**Public repos.** `add` asks GitHub whether the repo is private and refuses a public one, or one it cannot confirm, unless `--allow-public` is passed. A fork's pull request could otherwise run code with the Docker socket (Linux) or as the user (macOS). The site's Runners docs carry the same warning and point to GitHub's "require approval for outside collaborators" setting.

**Restart.** `start` installs a LaunchAgent (`dev.getnoodle.runners`, `KeepAlive` on unsuccessful exit), so runners come back after login and after a crash. `stop` removes it, so off stays off.

**Surfaces.**
- CLI: `noodle runners add [owner/repo] [--macos] [--allow-public]` (with no repo, the current folder's GitHub `origin`; it turns runners on when signed in), `remove`, `list`, `repos` (repos you administer, for the picker), `start`, `stop`, `status` and `check <owner/repo>`.
- App: a Runners page in the sidebar with on/off and live status, a repo picker fed by `runners repos`, each repo's last job and result, copyable `runs-on` lines, and a per-repo check.
- `check` reads `.github/workflows/*.yml` through the contents API (no clone) and suggests a `runs-on` per job. It never edits files, and its detection is keyword matching on step text, so treat it as a hint.

**Left out.** Windows jobs, x86-only Linux jobs and organisation-level runners.

## Consequences

- Runners cost nothing while off. While on, the cost is one polling helper and the runners it starts.
- Linux jobs share a Docker socket and a per-repo cache, and macOS jobs run as the user. Both rest on the repo being trusted, which the public-repo refusal enforces by default.
- Laptops keep awake only while a job runs.

## Alternatives considered

1. **Actions Runner Controller on `noodle kubernetes`.** Works, and passed a test, but needs a cluster, Helm and a GitHub App or PAT secret in the cluster. Too much for "one line".
2. **A long-lived runner registered per repo.** Simple, but a job can leave state behind, and an idle runner is a standing process.
3. **JIT runners, one per job, from an on-demand helper.** Chosen.
