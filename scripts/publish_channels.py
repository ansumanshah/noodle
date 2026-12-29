"""Publish Homebrew and Pages after the source tag and GitHub release are verified."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from uuid import uuid4


REPO = "ansumanshah/noodle"
TAP_REPO = "ansumanshah/homebrew-tap"
TAP_CASK = "Casks/noodle.rb"
CASK = "packaging/homebrew/" + TAP_CASK
FEED = "updates/arm64/appcast.json"
SITE = "https://getnoodle.dev"
SITE_MARKER = ".well-known/noodle-release.json"
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"
SHA256 = r"[0-9a-f]{64}"
CHUNK = 1024 * 1024
PUBLIC_HOSTS = {
    "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com",
    "raw.githubusercontent.com", "getnoodle.dev", "www.getnoodle.dev",
}


class PublishChannelsError(RuntimeError):
    """A failure message safe to show without child-process output."""


def require(condition, message):
    if not condition:
        raise PublishChannelsError(message)


def run(label, directory, *command, env=None, timeout=900):
    environment = dict(os.environ if env is None else env)
    environment.update(GH_HOST="github.com", CI="true", GIT_TERMINAL_PROMPT="0", GH_PROMPT_DISABLED="1")
    try:
        return subprocess.run(
            command, cwd=directory, env=environment, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, timeout=timeout,
        ).stdout
    except subprocess.CalledProcessError as error:
        raise PublishChannelsError(f"{label} failed (exit {error.returncode}).") from None
    except subprocess.TimeoutExpired:
        raise PublishChannelsError(f"{label} timed out.") from None
    except OSError:
        raise PublishChannelsError(f"Could not start {label}.") from None


def git(label, directory, *args):
    internal = {"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"}
    env = {key: value for key, value in os.environ.items()
           if key not in internal and not key.startswith(("GIT_AUTHOR_", "GIT_COMMITTER_"))}
    return run(label, directory, "git", "-c", "core.hooksPath=/dev/null", *args, env=env)


def build_environment():
    # Tool locations and locale are enough for installing the public lockfile and building the site.
    keys = {"PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "XDG_CACHE_HOME", "XDG_CONFIG_HOME",
            "XDG_DATA_HOME", "XDG_STATE_HOME", "BUILD_QUEUE_STATE_DIR"}
    return {key: os.environ[key] for key in keys if key in os.environ}


def json_object(data, label):
    try:
        result = json.loads(data)
    except (ValueError, UnicodeError):
        raise PublishChannelsError(f"{label} did not return valid JSON.") from None
    require(isinstance(result, dict), f"{label} did not return a JSON object.")
    return result


def version_parts(version, label):
    require(isinstance(version, str) and re.fullmatch(VERSION, version), f"Invalid {label} version.")
    return tuple(map(int, version.split(".")))


def cask_version(cask):
    match = re.search(rb'^\s*version "([0-9.]+)"\s*$', cask, re.MULTILINE)
    require(match, "Missing version in the Noodle cask.")
    return match[1].decode("ascii")


def stream_hash(stream, size):
    digest = hashlib.sha256()
    remaining = size
    while remaining:
        chunk = stream.read(min(remaining, CHUNK))
        if not chunk:
            break
        remaining -= len(chunk)
        digest.update(chunk)
    require(remaining == 0 and not stream.read(1), "Asset length did not match the release.")
    return digest.hexdigest()


def check_url(url):
    parsed = urlsplit(url)
    require(
        parsed.scheme == "https" and parsed.netloc in PUBLIC_HOSTS,
        "Public request left the expected HTTPS hosts.",
    )


class PublicRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        check_url(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class PublicReadError(PublishChannelsError):
    def __init__(self, label, status=None):
        super().__init__(f"{label} failed" + (f" (HTTP {status})." if status else "."))
        self.status = status


def public_read(url, label, read):
    check_url(url)
    request = Request(url, headers={"User-Agent": "Noodle release checks", "Cache-Control": "no-cache"})
    # Do not load CLI credentials, cookies, .netrc, or proxy credentials for public checks.
    opener = build_opener(ProxyHandler({}), PublicRedirect())
    try:
        with opener.open(request, timeout=30) as response:
            require(response.status == 200, f"{label} did not return HTTP 200.")
            return read(response)
    except HTTPError as error:
        error.close()
        raise PublicReadError(label, error.code) from None
    except (URLError, OSError):
        raise PublicReadError(label) from None


def fresh(url):
    return f"{url}?release_check={uuid4().hex}"


def public_bytes(url, label, limit=8 * CHUNK, missing_ok=False):
    try:
        result = public_read(fresh(url), label, lambda stream: stream.read(limit + 1))
    except PublicReadError as error:
        if missing_ok and error.status == 404:
            return None
        raise
    require(len(result) <= limit, f"{label} exceeded the expected size.")
    return result


def verify_release(root, version, cask, feed):
    stem = f"Noodle-{version}"
    tag = f"v{version}"
    dmg = f"{stem}.dmg"
    zip_name = f"{stem}-arm64.zip"
    files = {
        dmg: dmg,
        zip_name: f"arm64/{zip_name}",
        f"{stem}-kernel-source.tar.gz": f"{stem}-kernel-source.tar.gz",
        f"{stem}-e2fsprogs-source.tar.gz": f"{stem}-e2fsprogs-source.tar.gz",
    }
    asset_root = Path(os.environ.get("NOODLE_RELEASE_OUT") or "build/release")
    directory = root / asset_root / version
    assets = {}
    for name, relative in files.items():
        path = directory / relative
        try:
            size = path.stat().st_size
            require(path.is_file() and size > 0, f"Missing or empty local asset {name}.")
            with path.open("rb") as stream:
                assets[name] = (size, stream_hash(stream, size))
        except OSError:
            raise PublishChannelsError(f"Could not read local asset {name}.") from None

    download = f"https://github.com/{REPO}/releases/download/{tag}"
    update = json_object(feed, "Committed appcast")
    size, digest = assets[zip_name]
    require(
        update.get("version") == version and update.get("arch") == "arm64"
        and update.get("sha256") == digest and update.get("length") == size
        and update.get("url") == f"{download}/{zip_name}",
        "The committed appcast does not pin the local arm64 update.",
    )
    cask_sha = re.search(rb'^\s*sha256 "([0-9a-f]{64})"', cask, re.MULTILINE)
    cask_url = b'url "https://github.com/ansumanshah/noodle/releases/download/v#{version}/Noodle-#{version}.dmg"'
    require(
        cask_version(cask) == version and cask_sha
        and cask_sha[1] == assets[dmg][1].encode("ascii")
        and any(line.strip() == cask_url for line in cask.splitlines()),
        "The committed cask does not pin the local disk image.",
    )

    release = json_object(
        run("GitHub release inspection", root, "gh", "release", "view", tag, "--repo", REPO,
            "--json", "assets,isDraft,isPrerelease,tagName"),
        "GitHub release",
    )
    require(
        release.get("tagName") == tag and release.get("isDraft") is False
        and release.get("isPrerelease") is False,
        "The GitHub release must be published for the requested version.",
    )
    entries = release.get("assets")
    require(
        isinstance(entries, list) and len(entries) == len(assets)
        and all(isinstance(entry, dict) and isinstance(entry.get("name"), str) for entry in entries)
        and {entry["name"] for entry in entries} == set(assets),
        "The GitHub release does not have exactly the four release assets.",
    )
    for entry in entries:
        name = entry["name"]
        size, digest = assets[name]
        require(
            entry.get("size") == size and entry.get("digest") == f"sha256:{digest}"
            and entry.get("state") == "uploaded",
            f"GitHub metadata does not match local asset {name}.",
        )
    for name in (dmg, zip_name):
        size, digest = assets[name]
        remote = public_read(
            f"{download}/{name}", f"Anonymous download of {name}",
            lambda stream: stream_hash(stream, size),
        )
        require(remote == digest, f"Anonymous download did not match the SHA-256 of {name}.")
    print("release: verified GitHub asset metadata and anonymous DMG and ZIP downloads", flush=True)


def eventually(label, check):
    for attempt in range(7):
        try:
            if check():
                return
        except PublicReadError as error:
            if error.status is not None and error.status < 500 and error.status not in (404, 429):
                raise
        if attempt < 6:
            time.sleep(5)
    raise PublishChannelsError(f"{label} is pending. Rerun publishing to verify it.")


def audit_cask(work, brew, tap):
    brew_temp = work / "brew-work"
    brew_temp.mkdir()
    brew_env = build_environment()
    brew_env.update(
        XDG_CONFIG_HOME=str(work / "brew-config"),
        HOMEBREW_CACHE=str(work / "brew-cache"),
        HOMEBREW_LOGS=str(work / "brew-logs"),
        HOMEBREW_TEMP=str(brew_temp),
        HOMEBREW_NO_ANALYTICS="1",
        HOMEBREW_NO_AUTO_UPDATE="1",
        HOMEBREW_NO_ENV_HINTS="1",
        HOMEBREW_NO_INSTALL_FROM_API="1",
        HOMEBREW_DEVELOPER="1",
    )
    binary = str(brew / "bin/brew")
    name = "ansumanshah/tap/noodle"
    run("Isolated Homebrew tap trust", tap, binary, "trust", "--tap", "ansumanshah/tap", env=brew_env)
    run("Homebrew cask audit", tap, binary, "audit", "--cask", "--skip-style", name, env=brew_env)
    run("Homebrew cask style", tap, binary, "style", str(tap / TAP_CASK), env=brew_env)


def publish_tap(root, work, version, cask):
    # A named audit needs a real tap on Homebrew 7. Give it a disposable Homebrew
    # checkout and trust store so it loads the candidate without touching the installed tap.
    repository = run("Homebrew repository lookup", root, "brew", "--repository").decode().strip()
    require(Path(repository).is_absolute(), "Homebrew did not report an absolute repository path.")
    brew = work / "homebrew"
    git("Isolated Homebrew checkout", root, "clone", "--shared", "--", repository, str(brew))
    vendor = "Library/Homebrew/vendor"
    run("Isolated Homebrew runtime copy", root, "cp", "-cR",
        str(Path(repository) / vendor) + "/.", str(brew / vendor), env=build_environment())
    tap = brew / "Library/Taps" / TAP_REPO
    tap.parent.mkdir(parents=True)
    git("Homebrew tap clone", work, "clone", "--", f"https://github.com/{TAP_REPO}.git", str(tap))
    branch = git("Homebrew tap branch lookup", tap, "symbolic-ref", "--short", "HEAD").decode().strip()
    raw_url = f"https://raw.githubusercontent.com/{TAP_REPO}/refs/heads/{quote(branch)}/{TAP_CASK}"
    target = tap / TAP_CASK
    require(target.is_file() and not target.is_symlink() and not target.parent.is_symlink(),
            "The tap must have a regular Noodle cask.")
    previous = target.read_bytes()
    if previous != cask:
        require(
            version_parts(cask_version(previous), "tap") < version_parts(version, "release"),
            "The tap already carries this version with different bytes, or a newer version.",
        )
        target.write_bytes(cask)
    audit_cask(work, brew, tap)
    require(target.read_bytes() == cask, "The audited cask changed during validation.")
    if previous != cask:
        email = git("Public Git identity lookup", root, "config", "--get", "user.email").decode().strip()
        require(re.fullmatch(r"(?:[0-9]+\+)?[a-zA-Z0-9-]+@users\.noreply\.github\.com", email),
                "Configure a GitHub noreply address as the source repository's Git user.email.")
        git("Homebrew cask staging", tap, "add", "--", TAP_CASK)
        paths = git("Homebrew cask diff check", tap, "diff", "--cached", "--name-only", "-z")
        require(paths == TAP_CASK.encode() + b"\0", "The tap update must contain only the Noodle cask.")
        git("Homebrew cask commit", tap, "-c", "commit.gpgSign=false",
            "-c", "user.name=Noodle", "-c", f"user.email={email}", "commit", "-m",
            f"Update Noodle to {version}", "--", TAP_CASK)
        committed = git("Homebrew committed cask check", tap, "show", f"HEAD:{TAP_CASK}")
        require(committed == cask, "The tap commit does not contain the audited cask.")
        git("Homebrew tap fast-forward push", tap, "-c", "push.followTags=false",
            "-c", "push.recurseSubmodules=no", "push", "origin", f"HEAD:refs/heads/{branch}")
    eventually("Public Homebrew cask verification", lambda: public_bytes(raw_url, "Public tap cask") == cask)
    print("release: verified the public Homebrew cask", flush=True)


def site_state(version, commit, feed):
    """Return None before deploying, False during propagation, and True once verified."""
    live_feed = public_bytes(f"{SITE}/{FEED}", "Production appcast", limit=CHUNK, missing_ok=True)
    if live_feed is not None:
        current = version_parts(json_object(live_feed, "Production appcast").get("version"), "appcast")
        wanted = version_parts(version, "release")
        require(current <= wanted, "The production appcast already advertises a newer version.")
        require(current != wanted or live_feed == feed, "The production appcast differs for this version.")

    marker = public_bytes(f"{SITE}/{SITE_MARKER}", "Production release marker", limit=CHUNK, missing_ok=True)
    if marker is None:
        return None
    deployed = json_object(marker, "Production release marker")
    deployed_version = version_parts(deployed.get("version"), "deployment")
    wanted = version_parts(version, "release")
    require(deployed_version <= wanted, "The production website already advertises a newer release.")
    if deployed_version != wanted:
        return None
    require(deployed.get("commit") == commit, "This version is already deployed from another commit.")
    homepage_sha = deployed.get("homepage_sha256")
    require(isinstance(homepage_sha, str) and re.fullmatch(SHA256, homepage_sha),
            "The production marker has no valid homepage SHA-256.")
    homepage = public_bytes(f"{SITE}/", "Production homepage")
    return live_feed == feed and hashlib.sha256(homepage).hexdigest() == homepage_sha


def publish_site(root, work, version, commit, feed):
    state = site_state(version, commit, feed)
    if state is None:
        source = work / "source"
        git("Website source clone", root, "clone", "--shared", "--no-checkout", "--", str(root), str(source))
        git("Website source checkout", source, "checkout", "--detach", commit)
        site = source / "website"
        env = dict(build_environment(), NOODLE_WEBSITE_RELEASE="1", NEXT_TELEMETRY_DISABLED="1")
        queue = shutil.which("build-queue")
        run("Website lockfile install", site, "bun", "install", "--frozen-lockfile", env=env)
        for check in ("typecheck", "build", "size"):
            command = ("bun", "run", check)
            run(f"Website {check}", site, *((queue, *command) if queue else command), env=env)
        require(not git("Website tracked-input check", source, "status", "--porcelain", "-uno"),
                "The website build changed tracked source.")
        out = site / "out"
        require((out / FEED).read_bytes() == feed, "The built appcast differs from the committed file.")
        homepage = (out / "index.html").read_bytes()
        require(homepage, "The built homepage is empty.")
        marker = out / SITE_MARKER
        marker.parent.mkdir(exist_ok=True)
        marker.write_text(json.dumps({
            "version": version,
            "commit": commit,
            "homepage_sha256": hashlib.sha256(homepage).hexdigest(),
        }) + "\n", encoding="utf-8")

        require(not any(path.is_symlink() for path in out.rglob("*")),
                "Website output must not contain symlinks.")
        run("Website secret scan", source, "gitleaks", "dir", "--redact=100", "--no-banner",
            "--ignore-gitleaks-allow", "--config", str(source / ".gitleaks.toml"), str(out), env=env)

        # Recheck after the build in case another publisher reached production first.
        state = site_state(version, commit, feed)
        if state is None:
            deploy_env = dict(os.environ, WRANGLER_SEND_METRICS="false")
            run("Cloudflare Pages deployment", site, "wrangler", "pages", "deploy", "out",
                "--project-name", "noodle", "--branch", "main", "--commit-hash", commit, env=deploy_env)
    if state is not True:
        eventually("Production website verification", lambda: site_state(version, commit, feed))
    print("release: verified the production homepage and signed appcast", flush=True)


def publish_channels(root: Path, version: str, commit: str) -> None:
    """Verify the public release and publish its cask and site from a fixed commit."""
    root = root.resolve()
    version_parts(version, "release")
    require(re.fullmatch(r"[0-9a-f]{40}", commit), "A full Git commit SHA is required.")
    cask = git("Committed cask read", root, "show", f"{commit}:{CASK}")
    feed = git("Committed appcast read", root, "show", f"{commit}:website/public/{FEED}")
    verify_release(root, version, cask, feed)
    try:
        with tempfile.TemporaryDirectory(prefix="noodle-publish-") as directory:
            work = Path(directory)
            publish_tap(root, work, version, cask)
            publish_site(root, work, version, commit, feed)
    except OSError as error:
        raise PublishChannelsError(f"A publishing file operation failed (errno {error.errno}).") from None
