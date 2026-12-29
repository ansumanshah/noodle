#!/usr/bin/env python3
"""Prepare and publish the reviewed Noodle release on main."""

import argparse
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parent.parent
REPO = "ansumanshah/noodle"
GITHUB = f"https://github.com/{REPO}"
ORIGIN_URLS = {GITHUB, f"{GITHUB}.git", f"git@github.com:{REPO}.git",
               f"ssh://git@github.com/{REPO}.git"}
PLIST = "app/Resources/Info.plist"
SITE = "website/src/lib/site.ts"
CASK = "packaging/homebrew/Casks/noodle.rb"
FEED = "website/public/updates/arm64/appcast.json"
MANIFEST = "SOURCE-MANIFEST.sha256"
PIN_PATHS = (CASK, FEED, MANIFEST)
VERSION = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
SHA = r"[a-f0-9]{40}"
WORKFLOWS = ("ci.yml", "website.yml")
WAIT_SECONDS = 3 * 60 * 60
POLL_SECONDS = 30


class PublishError(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise PublishError(message)


def version_number(version):
    return tuple(int(part) for part in version.split("."))


def read_release_plist(data):
    plist = plistlib.loads(data)
    version = plist["CFBundleShortVersionString"]
    build = str(plist["CFBundleVersion"])
    require(isinstance(version, str) and re.fullmatch(VERSION, version),
            "The app version must have three numeric components.")
    require(re.fullmatch(r"[1-9][0-9]*", build), "The app build must be a positive integer.")
    return version, int(build)


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


class Publisher:
    def __init__(self, root):
        self.root = root
        self.version, self.build = read_release_plist((root / PLIST).read_bytes())
        self.tag = f"v{self.version}"
        self.tag_ref = f"refs/tags/{self.tag}"
        self.subject = f"chore: pin Noodle {self.version} release"
        self.dmg = f"Noodle-{self.version}.dmg"
        self.zip = f"Noodle-{self.version}-arm64.zip"
        self.assets = (self.dmg, self.zip, f"Noodle-{self.version}-kernel-source.tar.gz",
                       f"Noodle-{self.version}-e2fsprogs-source.tar.gz")
        self.notes = f"docs/releases/{self.version}.md"
        self.archive_url = f"{GITHUB}/releases/download/{self.tag}/{self.zip}"
        self.env = os.environ.copy()
        # Pin source inputs and confirmations regardless of overrides for individual dev commands.
        for key in ("NOODLE_RELEASE_OUT", "NOODLE_BIN_DIR", "NOODLE_APP_BIN_DIR",
                    "NOODLE_KERNEL", "NOODLE_KERNEL_SOURCE_DIR", "NOODLE_PUBLIC_GITHUB_URL",
                    "NOODLE_APP_BUILD_FLAGS", "NOODLE_CONFIRM_NOTARIZE", "NOODLE_CONFIRM_PUBLISH",
                    "GATE_BASE", "GATE_PATHS", "NOODLE_VM_LOCK_HELD", "STEPS", "SWIFT_TEST_FLAGS",
                    "E2E_AREA", "E2E_CASES_FILE", "E2E_SKIP_FILE", "E2E_SOCKET", "E2E_SHARD",
                    "E2E_TRACE", "NOODLE_E2E_EXTERNAL", "GIT_DIR", "GIT_WORK_TREE",
                    "GIT_INDEX_FILE", "GIT_COMMON_DIR"):
            self.env.pop(key, None)
        self.env.update(
            NOODLE_VERSION=self.version, NOODLE_BUILD=str(self.build),
            NOODLE_UPDATE_ZIP_URL=self.archive_url, NOODLE_BUILDKIT_ADAPTER="bundle",
            NOODLE_E2FSPROGS_SOURCE="asset", NOODLE_NO_ACTIVATE="1",
            GATE_FRESH="1", GATE_DRY="0", GATE_SELECT="0", GATE_VM_POOL="0", GATE_PERF="1",
            GIT_TERMINAL_PROMPT="0", GH_PROMPT_DISABLED="1", GH_HOST="github.com",
        )

    def validate_metadata(self):
        notes = (self.root / self.notes).read_text()
        require(re.search(rf"^# Noodle {re.escape(self.version)}(?: [^\n]+)?$", notes, re.M),
                "The release notes need a heading for the exact app version.")
        site = (self.root / SITE).read_text()
        values = {
            "version": self.version,
            "url": f"{GITHUB}/releases/download/{self.tag}/{self.dmg}",
            "notes": f"{GITHUB}/releases/tag/{self.tag}",
        }
        block = re.search(r"^  release: \{\n(.*?)^  \},?$", site, re.M | re.S)
        require(block and all(
            re.findall(rf"^\s*{key}: ['\"]([^'\"]+)['\"],?$", block[1], re.M) == [value]
            for key, value in values.items()
        ), "The website release must identify the exact version, installer and release notes.")

    def plan(self):
        self.validate_metadata()
        print(f"Noodle {self.version} (build {self.build})")
        print(f"Review clean main and {self.notes}.")
        print("Run the full release gate, sign and notarize the app and DMG, and sign the update feed.")
        print("Pin the cask, feed and public source manifest in one commit.")
        print(f"Push main and {self.tag} atomically, then verify CI and website for that commit.")
        print("Create the GitHub release, verify downloads, and publish Homebrew and the website.")
        print("Run with --publish to carry out this plan.")

    def run(self, args, label, *, extra_env=None, timeout=None, allow_failure=False, capture=True):
        try:
            result = subprocess.run(
                args, cwd=self.root, env=self.env | (extra_env or {}),
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, timeout=timeout,
            )
        except subprocess.TimeoutExpired:
            raise PublishError(f"{label} timed out.") from None
        except OSError:
            raise PublishError(f"{label} could not start.") from None
        if result.returncode != 0:
            if allow_failure and result.returncode == 1:
                return None
            raise PublishError(f"{label} failed (exit {result.returncode}).")
        return result.stdout.decode("utf-8").strip() if capture else ""

    def git(self, *args, **kwargs):
        return self.run(("git", *args), f"Git {args[0]}", **kwargs)

    def run_build(self, args, label, **kwargs):
        queue = shutil.which("build-queue")
        return self.run((queue, *args) if queue else args, label, capture=False, **kwargs)

    def clean_head(self):
        require(self.git("symbolic-ref", "--quiet", "--short", "HEAD") == "main",
                "Publish from main.")
        require(not self.git("status", "--porcelain", "--untracked-files=all"),
                "The working tree and index must be clean.")
        return self.git("rev-parse", "HEAD")

    def remote_refs(self):
        refs = {}
        for line in self.git("ls-remote", "origin", "refs/heads/main", "refs/tags/v*",
                             timeout=60).splitlines():
            commit, ref = line.split("\t", 1)
            require(re.fullmatch(SHA, commit), "Origin returned an invalid object ID.")
            refs[ref] = commit
        require("refs/heads/main" in refs, "Origin has no main branch.")
        return refs

    def remote_tag(self, refs, tag_ref):
        return refs.get(f"{tag_ref}^{{}}", refs.get(tag_ref))

    def check_origin(self):
        for options in ((), ("--push",)):
            urls = self.git("remote", "get-url", "--all", *options, "origin").splitlines()
            require(len(urls) == 1 and urls[0] in ORIGIN_URLS,
                    "Origin must have one canonical Noodle fetch URL and push URL.")

    def preflight(self, head):
        self.check_origin()
        require(self.git("rev-parse", "--is-shallow-repository") == "false",
                "Publish from a full checkout.")
        refs = self.remote_refs()
        upstream = refs["refs/heads/main"]
        self.git("fetch", "--no-tags", "--no-prune", "--no-recurse-submodules",
                 "origin", "refs/heads/main", timeout=120)
        require(self.git("rev-parse", "FETCH_HEAD") == upstream,
                "Origin main moved during preflight. Run the preflight again.")
        require(self.git("merge-base", upstream, head) == upstream,
                "Local main must contain the current origin main.")
        previous = {}
        for ref in refs:
            match = re.fullmatch(rf"refs/tags/v({VERSION})", ref)
            if match and ref != self.tag_ref:
                previous[version_number(match[1])] = ref
        if previous:
            latest = max(previous)
            require(version_number(self.version) > latest, "The release version is stale.")
            prior_commit = self.remote_tag(refs, previous[latest])
            prior = self.git("show", f"{prior_commit}:{PLIST}")
            _, prior_build = read_release_plist(prior.encode())
            require(self.build > prior_build, "The app build must exceed the last tagged build.")
        upstream_tag = self.remote_tag(refs, self.tag_ref)
        local_tag = self.git("rev-parse", "--verify", "--quiet", f"{self.tag_ref}^{{commit}}",
                             allow_failure=True)
        require(not local_tag or local_tag == head, "The local release tag names a different commit.")
        require(not upstream_tag or upstream_tag == upstream == head,
                "The upstream release tag and main must name this exact candidate.")
        return upstream, upstream_tag, local_tag

    def pinned(self, head):
        subject = self.git("show", "-s", "--format=%s", head)
        if subject != self.subject:
            return False
        changed = self.git("diff-tree", "--no-commit-id", "--name-only", "-r", head).splitlines()
        require(set(changed) == set(PIN_PATHS),
                "The release pin commit must change exactly the cask, feed and manifest.")
        return True

    def validate_pins(self, *, local_assets=False):
        cask = (self.root / CASK).read_text()
        require(re.findall(r'^  version "([^"]+)"', cask, re.M) == [self.version],
                "The cask must pin the exact app version.")
        hashes = re.findall(r'^  sha256 "([a-f0-9]{64})"', cask, re.M)
        require(len(hashes) == 1, "The cask must pin the installer SHA-256.")
        feed = json.loads((self.root / FEED).read_text())
        require(feed.get("version") == self.version and feed.get("build") == self.build
                and feed.get("arch") == "arm64" and feed.get("url") == self.archive_url,
                "The feed must pin the exact version, build, architecture and archive URL.")
        require(len(base64.b64decode(feed.get("signature", ""), validate=True)) == 64
                and isinstance(feed.get("length"), int) and feed["length"] > 0
                and re.fullmatch(r"[a-f0-9]{64}", feed.get("sha256", "")),
                "The feed must contain a signature and pin the update archive.")
        if local_assets:
            out = self.root / "build" / "release" / self.version
            archive = out / "arm64" / self.zip
            require(digest(out / self.dmg) == hashes[0], "The local DMG does not match the cask.")
            require(archive.stat().st_size == feed["length"] and digest(archive) == feed["sha256"],
                    "The local archive does not match the signed feed.")

    def prepare(self, head):
        key = self.env.get("NOODLE_UPDATE_KEY_FILE")
        require(key and key != "-", "Set NOODLE_UPDATE_KEY_FILE to a readable signing key file.")
        plist = plistlib.loads((self.root / PLIST).read_bytes())
        public_key = self.run(("swift", "scripts/update-sign.swift", "public", key),
                              "Update signing key check")
        require(public_key == plist.get("NoodleUpdatePublicKey"),
                "The signing key does not match the app's pinned update public key.")
        print("Running the full release gate.", flush=True)
        self.run(("just", "gate"), "Release gate (see build/gate/summary.txt)", capture=False)
        require(self.clean_head() == head, "Main moved during the release gate.")
        print("Building and notarizing the app and signing the update feed.", flush=True)
        self.run_build(("scripts/release.sh", "build"), "Signed app build")
        built = self.root / "build/Noodle.app/Contents/Info.plist"
        require(read_release_plist(built.read_bytes()) == (self.version, self.build),
                "The built app has different release metadata.")
        require(self.clean_head() == head, "Main moved during the signed build.")
        self.run_build(("scripts/release.sh", "notarize"), "App and DMG notarization",
                       extra_env={"NOODLE_CONFIRM_NOTARIZE": "1", "BUILD_QUEUE_STALL": "0"})
        self.run_build(("scripts/release.sh", "feed"), "Signed update feed")
        self.validate_pins(local_assets=True)
        self.run(("scripts/release.sh", "verify"), "Release artifact verification", capture=False)
        self.run((sys.executable, "scripts/privacy.py", "manifest"), "Public manifest generation",
                 capture=False)
        require(self.git("rev-parse", "HEAD") == head
                and not self.git("diff", "--cached", "--name-only")
                and not self.git("ls-files", "--others", "--exclude-standard")
                and set(self.git("diff", "--name-only").splitlines()) == set(PIN_PATHS),
                "Expected only unstaged changes to the cask, feed and manifest.")
        self.git("commit", "--signoff", "--only", "-m", self.subject, "--", *PIN_PATHS,
                 capture=False)
        candidate = self.clean_head()
        require(self.git("rev-parse", "HEAD^") == head and self.pinned(candidate),
                "The pin commit must directly follow the verified source commit.")
        return candidate

    def public_release(self):
        replies = self.run(("gh", "api", "--paginate", "--slurp",
                            f"repos/{REPO}/releases?per_page=100"),
                           "GitHub release lookup", timeout=60)
        releases = [release for page in json.loads(replies) for release in page
                    if release.get("tag_name") == self.tag]
        if not releases:
            return False
        require(len(releases) == 1 and releases[0].get("draft") is False
                and releases[0].get("prerelease") is False,
                "GitHub has a draft or conflicting release for this tag. Review it before retrying.")
        assets = {asset["name"] for asset in releases[0]["assets"]
                  if asset["state"] == "uploaded" and asset["size"] > 0}
        require(assets == set(self.assets),
                "GitHub already has a release with a different set of assets.")
        return True

    def verify_remote(self, commit):
        self.check_origin()
        refs = self.remote_refs()
        require(refs["refs/heads/main"] == self.remote_tag(refs, self.tag_ref) == commit,
                "Origin main and the release tag do not match the candidate.")

    def wait_for_workflows(self, commit):
        pending = set(WORKFLOWS)
        deadline = time.monotonic() + WAIT_SECONDS
        for workflow in WORKFLOWS:
            print(f"Waiting for {workflow} on {commit}.", flush=True)
        while pending:
            for workflow in sorted(pending):
                remaining = deadline - time.monotonic()
                require(remaining > 0, "Timed out waiting for the release workflows.")
                output = self.run(("gh", "run", "list", "--repo", REPO, "--workflow", workflow,
                                   "--branch", "main", "--event", "push", "--commit", commit,
                                   "--limit", "1", "--json", "headSha,status,conclusion"),
                                  f"GitHub workflow {workflow}", timeout=min(60, remaining))
                runs = json.loads(output)
                if not runs:
                    continue
                run = runs[0]
                require(run["headSha"] == commit, f"{workflow} returned a run for another commit.")
                if run["status"] == "completed":
                    require(run["conclusion"] == "success", f"{workflow} did not pass.")
                    pending.remove(workflow)
            if pending:
                time.sleep(max(0, min(POLL_SECONDS, deadline - time.monotonic())))

    def publish(self, publish_channels):
        head = self.clean_head()
        self.validate_metadata()
        upstream, upstream_tag, local_tag = self.preflight(head)
        released = self.public_release()
        pinned = self.pinned(head)
        require(pinned or not (released or upstream_tag or local_tag),
                "The tag must identify a committed release candidate.")
        require(not released or upstream_tag, "The existing GitHub release needs the exact remote tag.")
        privacy_env = {"NOODLE_PRIVACY_BASE": upstream}
        self.run((sys.executable, "scripts/privacy.py", "check"), "Public source and history check",
                 extra_env=privacy_env, capture=False)
        if not pinned:
            head = self.prepare(head)
            self.run((sys.executable, "scripts/privacy.py", "check"), "Candidate source and history check",
                     extra_env=privacy_env, capture=False)
        self.validate_pins(local_assets=not released)
        if not released:
            # Without its confirmation variable, release.sh checks artifact provenance and prints a plan.
            self.run(("scripts/release.sh", "github"), "GitHub release preflight", capture=False)
        if not upstream_tag:
            require(self.clean_head() == head, "Main changed after release preparation.")
            self.check_origin()
            refs = self.remote_refs()
            require(refs["refs/heads/main"] == upstream and not self.remote_tag(refs, self.tag_ref),
                    "Origin changed during release preparation.")
            if not local_tag:
                self.git("tag", self.tag, head)
            require(self.git("rev-parse", f"{self.tag_ref}^{{commit}}") == head,
                    "The local release tag does not match the candidate.")
            print(f"Pushing the reviewed candidate and {self.tag}.", flush=True)
            self.run(("git", "-c", "remote.origin.mirror=false", "push", "--atomic",
                      "--no-follow-tags", "--recurse-submodules=no", "origin",
                      f"{head}:refs/heads/main", f"{self.tag_ref}:{self.tag_ref}"),
                     "Atomic Git push", timeout=120)
        self.verify_remote(head)
        self.wait_for_workflows(head)
        self.verify_remote(head)
        require(self.clean_head() == head, "Main changed while waiting for release workflows.")
        if not released:
            print("Publishing the GitHub release.", flush=True)
            self.run(("scripts/release.sh", "github"), "GitHub release creation",
                     extra_env={"NOODLE_CONFIRM_PUBLISH": "1"}, timeout=900, capture=False)
            require(self.public_release(), "GitHub did not report the new release.")
        self.verify_remote(head)
        publish_channels(self.root, self.version, head)
        print(f"Published Noodle {self.version} from {head}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--publish", action="store_true", help="run the release and publish it")
    args = parser.parse_args()
    try:
        if not args.publish:
            Publisher(ROOT).plan()
            return 0
        from publish_channels import PublishChannelsError, publish_channels

        lock = ROOT / "build" / ".publish.lock"
        lock.parent.mkdir(exist_ok=True)
        with lock.open("a") as stream:
            try:
                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise PublishError("Another publish process is running in this checkout.") from None
            try:
                Publisher(ROOT).publish(publish_channels)
            except PublishChannelsError as error:
                raise PublishError(str(error)) from None
    except PublishError as error:
        print(f"Publish stopped. {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, ImportError):
        print("Publish stopped. A required release file, module or response is missing or invalid.",
              file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
