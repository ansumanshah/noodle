# Contributing

Noodle is in public beta. The most useful changes fix broken flows, UI bugs, Docker compatibility and release reliability. Open an issue before starting a new feature.

## First checkout

Review the repository before trusting its tools. Install Git, Python 3.11 or later, Just and Gitleaks. Run `just privacy-install` once per clone. Git does not run hooks automatically from a project you just downloaded. If you maintain your own hooks, run `python3 -B scripts/privacy.py pre-commit` from the repository root and forward Git's pre-push input to `python3 -B scripts/privacy.py pre-push`. Keep any existing checks.

Use a GitHub no-reply address if you want to keep your email private. Review your sign-off, screenshots and commit messages too. Use synthetic data for examples. Keep credentials, private notes, database copies and signing files outside the checkout.

## Before committing

1. Stage the specific files you intend to share. Review new files, removals and changes with `git diff --cached`.
2. Run `just manifest` to hash the working copies of tracked paths, then `git add SOURCE-MANIFEST.sha256`. Finish or set aside unrelated edits first. The hook checks the exact staged bytes.
3. Commit with `git commit --signoff`. Run `just ci-release-checks` before pushing. It checks the committed tree and outgoing history, including changes to the website. A file deleted by a later commit still exists in the earlier commit.

If a check fails, fix the offending commit before sharing it. Report exposed credentials privately and revoke them. A later deletion cannot remove a secret from existing clones.

## Build and test

Install the toolchains with `mise trust && mise install`. Run `just test-unit` for engine changes, `just test-app` for app changes, and exercise affected Docker behaviour with `just e2e`. Run `just test-release-source` and `just test-source-preview` for packaging changes. The website uses `bun install --frozen-lockfile` and `bun run build` from `website/`, and `bun run typecheck` there too.

The Swift disk tests need the pinned e2fsprogs tools in `build/resources`. `just resources` stages them along with the guest resources. The full VM suite requires an Apple silicon Mac and a matching kernel. Hosted CI cannot replace that check.

Update the [protocol](docs/architecture/protocol.md) before changing either side of a wire operation. Keep daemon code free of UI frameworks. Run GUI checks with `NOODLE_NO_ACTIVATE=1` and disposable data.

Contributions use the [Developer Certificate of Origin](https://developercertificate.org/). Sign off each commit with `git commit --signoff` and submit contributions under Apache-2.0. Report security problems through [SECURITY.md](SECURITY.md).
