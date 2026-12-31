"""Publish only replayed aggregates from a private copy of the reviewed benchmark site."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import urllib.error
import urllib.request

import bugfix_export
import bugfix_run as runner

DATA = "data/m4-bugfix.json"
FEED = "updates/arm64/appcast.json"
RESOURCE = "app/Sources/NoodleApp/Resources/m4-bugfix.json"
PROJECT = ["--project-name", "noodle"]


def live(path):
    try:
        with urllib.request.urlopen("https://getnoodle.dev/" + path, timeout=20) as response:
            if response.url != "https://getnoodle.dev/" + path:
                raise ValueError("Unexpected production redirect")
            return response.read(1 << 20)
    except urllib.error.HTTPError as error:
        if error.code == 404 and path == DATA:
            return b"[]"
        raise


def run(site, *args):
    env = dict(os.environ, NOODLE_WEBSITE_RELEASE="1", NEXT_TELEMETRY_DISABLED="1",
               WRANGLER_SEND_METRICS="false", NODE_USE_SYSTEM_CA="1")
    return subprocess.check_output(args, cwd=site, timeout=480, env=env, stdin=subprocess.DEVNULL, text=True)


def current(site):
    listing = run(site, "wrangler", "pages", "deployment", "list", *PROJECT, "--environment", "production", "--json")
    deployment = json.loads(listing)[0]
    if deployment["Environment"] != "Production" or deployment["Branch"] != "main":
        raise ValueError("Unexpected Pages production branch")
    return deployment


def snapshot(site):
    digest = hashlib.sha256()
    for folder in ("out", "functions", "wrangler.toml"):
        root = site / folder
        for path in sorted([root, *root.rglob("*")]):
            if path.is_symlink():
                raise ValueError("Unexpected publication symlink")
            if path.is_file():
                digest.update(path.relative_to(site).as_posix().encode() + b"\0")
                digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def build(site, rows):
    out = site / "out"
    for command in ("typecheck", "build", "size"):
        run(site, "bun", "run", command)
    run(site, "bun", "test", "tests/measurements.test.ts")
    if (out / FEED).read_bytes() != (site / "public" / FEED).read_bytes():
        raise ValueError("Unexpected appcast")
    if json.loads((out / DATA).read_text()) != rows:
        raise ValueError("Unexpected website results")
    run(site, "gitleaks", "dir", "--redact=100", "--no-banner", "--ignore-gitleaks-allow",
        "--config", "../.gitleaks.toml", "out")


def publish(worker, folder, config):
    state = worker / "publication.json"
    source = worker / "publication"
    site = source / "website"
    dest = source / RESOURCE
    bugfix_export.export(folder, dest)
    rows = json.loads(dest.read_text())
    if not rows:
        raise ValueError("No verified results")
    digest = hashlib.sha256(dest.read_bytes()).hexdigest()
    prior = json.loads(state.read_text()) if state.exists() else {}
    if prior.get("published") == digest:
        return True

    def save(status, **updates):
        prior.update(updates, status=status)
        runner.write(state, prior)

    if prior.get("built") != digest:
        save("building")
        build(site, rows)
        save("built", built=digest, snapshot=snapshot(site))
    save("waiting for Pages access or production verification")
    deployment = current(site)
    if live(FEED) != (site / "public" / FEED).read_bytes():
        raise ValueError("Production release changed")
    remote = json.loads(live(DATA))
    if remote != rows:
        if deployment["Id"] != prior.get("deployment", config["deployment"]):
            raise ValueError("Production deployment changed. Review a fresh site snapshot.")
        if not isinstance(remote, list) or any(row not in rows for row in remote):
            raise ValueError("Would discard published results")
        if not runner.idle() or runner.runtime.memory()[0] != 1:
            return False
        if snapshot(site) != prior.get("snapshot") or json.loads((site / "out" / DATA).read_text()) != rows:
            raise ValueError("Website changed after build")
        if current(site)["Id"] != deployment["Id"]:
            raise ValueError("Production changed during verification")
        save("deploying")
        run(site, "wrangler", "pages", "deploy", "out", *PROJECT, "--branch", "main",
            "--commit-hash", config["commit"], "--commit-message", "Update verified Mac mini coding results")
        deployment = current(site)
        if json.loads(live(DATA)) != rows:
            return False
    if deployment["Source"] != config["commit"][:7]:
        raise ValueError("Verify the live deployment before continuing")
    save("published", deployment=deployment["Id"], published=digest)
    return True


if __name__ == "__main__":
    os.umask(0o077)
    runner.verify_machine()
    root = Path(__file__).resolve().parents[1]
    settings = json.loads((root / "config.json").read_text())
    os.environ["CLOUDFLARE_ACCOUNT_ID"] = settings["account"]
    if not publish(root, runner.HOME / "benchmarks", settings):
        raise SystemExit(1)
