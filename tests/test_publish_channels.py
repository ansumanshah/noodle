"""Fixture coverage for channel publishing. No commands or network requests run."""

import hashlib
from io import BytesIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import publish_channels as channels


class PublishChannelsTests(unittest.TestCase):
    version = "26.12.12"
    commit = "1" * 40
    homepage = b"<!doctype html><title>Noodle</title>"

    def setUp(self):
        folder = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(folder) / "checkout"
        self.root.mkdir()
        stem = f"Noodle-{self.version}"
        self.dmg = f"{stem}.dmg"
        self.update = f"{stem}-arm64.zip"
        self.assets = {
            self.dmg: b"signed disk image",
            self.update: b"signed update archive",
            f"{stem}-kernel-source.tar.gz": b"kernel source",
            f"{stem}-e2fsprogs-source.tar.gz": b"e2fsprogs source",
        }
        self.api = {
            "tagName": f"v{self.version}",
            "isDraft": False,
            "isPrerelease": False,
            "assets": [
                {"name": name, "size": len(data), "digest": f"sha256:{self.digest(data)}", "state": "uploaded"}
                for name, data in self.assets.items()
            ],
        }
        self.cask = (
            f'version "{self.version}"\n'
            f'sha256 "{self.digest(self.assets[self.dmg])}"\n'
            'url "https://github.com/ansumanshah/noodle/releases/download/v#{version}/Noodle-#{version}.dmg"\n'
        ).encode()
        self.feed = json.dumps({
            "version": self.version,
            "arch": "arm64",
            "url": f"https://github.com/{channels.REPO}/releases/download/v{self.version}/{self.update}",
            "length": len(self.assets[self.update]),
            "sha256": self.digest(self.assets[self.update]),
        }).encode()
        self.tap_cask = b'version "26.12.11"\n'
        self.live_feed = b'{"version":"26.12.11"}'
        self.live_marker = None
        self.live_homepage = None
        self.failed_command = None
        self.built_feed = self.feed
        self.events = []
        self.enterContext(patch.dict("os.environ", {
            "NOODLE_RELEASE_OUT": str(self.root / "assets"),
            "CLOUDFLARE_API_TOKEN": "fixture-cloudflare-token",
            "GH_TOKEN": "fixture-github-token",
            "NOODLE_UPDATE_KEY_FILE": "fixture-signing-key",
        }))
        self.enterContext(patch.object(channels.shutil, "which", return_value="/fixture/build-queue"))
        for name, data in self.assets.items():
            subdirectory = "arm64" if name == self.update else ""
            asset = self.root / "assets" / self.version / subdirectory / name
            asset.parent.mkdir(parents=True, exist_ok=True)
            asset.write_bytes(data)
        self.commands = self.enterContext(patch.object(channels, "run", side_effect=self.run_fixture))
        self.enterContext(patch.object(channels, "public_read", side_effect=self.read_fixture))
        self.enterContext(patch.object(channels.time, "sleep"))

    @staticmethod
    def digest(data):
        return hashlib.sha256(data).hexdigest()

    def run_fixture(self, label, directory, *args, **kwargs):
        self.events.append(label)
        if label == self.failed_command:
            raise channels.PublishChannelsError(f"{label} fixture failed.")
        if label == "Committed cask read":
            self.assertEqual(args[-1], f"{self.commit}:{channels.CASK}")
            return self.cask
        if label == "Committed appcast read":
            self.assertEqual(args[-1], f"{self.commit}:website/public/{channels.FEED}")
            return self.feed
        if label == "GitHub release inspection":
            return json.dumps(self.api).encode()
        if label == "Homebrew repository lookup":
            return b"/fixture/homebrew\n"
        if label == "Homebrew tap clone":
            target = Path(args[-1]) / channels.TAP_CASK
            target.parent.mkdir(parents=True)
            target.write_bytes(self.tap_cask)
        if label == "Homebrew tap branch lookup":
            return b"main\n"
        if label in ("Homebrew cask audit", "Homebrew cask style"):
            self.assertEqual((directory / channels.TAP_CASK).read_bytes(), self.cask)
            self.assertNotEqual(args[0], "brew")
            self.assertTrue(args[0].endswith("/homebrew/bin/brew"))
            self.assertIn("XDG_CONFIG_HOME", kwargs["env"])
            self.assertTrue(Path(kwargs["env"]["HOMEBREW_TEMP"]).is_dir())
            if label.endswith("audit"):
                self.assertEqual(args[-1], "ansumanshah/tap/noodle")
        if label == "Homebrew cask diff check":
            return b"Casks/noodle.rb\0"
        if label == "Public Git identity lookup":
            return b"123+fixture@users.noreply.github.com\n"
        if label == "Homebrew cask commit":
            self.assertIn("user.email=123+fixture@users.noreply.github.com", args)
        if label == "Homebrew committed cask check":
            return (directory / channels.TAP_CASK).read_bytes()
        if label == "Homebrew tap fast-forward push":
            self.assertEqual(args[-3:], ("push", "origin", "HEAD:refs/heads/main"))
            self.assertFalse(any("force" in arg for arg in args))
            self.tap_cask = (directory / channels.TAP_CASK).read_bytes()
        if label == "Website source checkout":
            self.assertEqual(args[-3:], ("checkout", "--detach", self.commit))
        if label in ("Website lockfile install", "Website typecheck", "Website build", "Website size"):
            for variable in ("CLOUDFLARE_API_TOKEN", "GH_TOKEN", "NOODLE_UPDATE_KEY_FILE"):
                self.assertNotIn(variable, kwargs["env"])
            if label != "Website lockfile install":
                self.assertEqual(args[:3], ("/fixture/build-queue", "bun", "run"))
        if label == "Website build":
            self.assertEqual(kwargs["env"]["NOODLE_WEBSITE_RELEASE"], "1")
            feed = directory / "out" / channels.FEED
            feed.parent.mkdir(parents=True)
            feed.write_bytes(self.built_feed)
            (directory / "out/index.html").write_bytes(self.homepage)
        if label == "Cloudflare Pages deployment":
            self.assertEqual(kwargs["env"]["CLOUDFLARE_API_TOKEN"], "fixture-cloudflare-token")
            self.assertEqual(args, (
                "wrangler", "pages", "deploy", "out", "--project-name", "noodle",
                "--branch", "main", "--commit-hash", self.commit,
            ))
            self.live_feed = (directory / "out" / channels.FEED).read_bytes()
            self.live_marker = (directory / "out" / channels.SITE_MARKER).read_bytes()
            self.live_homepage = (directory / "out/index.html").read_bytes()
        return b""

    def read_fixture(self, url, label, read):
        self.events.append(label)
        parsed = urlsplit(url)
        if parsed.hostname == "github.com":
            body = self.assets[parsed.path.rsplit("/", 1)[-1]]
        elif parsed.hostname == "raw.githubusercontent.com":
            self.assertTrue(parsed.path.endswith("/refs/heads/main/Casks/noodle.rb"))
            body = self.tap_cask
        else:
            self.assertEqual(parsed.hostname, "getnoodle.dev")
            self.assertTrue(parsed.query.startswith("release_check="))
            body = {
                f"/{channels.FEED}": self.live_feed,
                f"/{channels.SITE_MARKER}": self.live_marker,
                "/": self.live_homepage,
            }[parsed.path]
        if body is None:
            raise channels.PublicReadError(label, 404)
        return read(BytesIO(body))

    def publish(self):
        return channels.publish_channels(self.root, self.version, self.commit)

    def test_verifies_public_release_before_publishing_and_reuses_existing_channels(self):
        self.publish()
        order = self.events
        self.assertLess(order.index(f"Anonymous download of {self.update}"), order.index("Homebrew tap clone"))
        self.assertLess(order.index("Homebrew cask audit"), order.index("Homebrew tap fast-forward push"))
        self.assertLess(order.index("Homebrew cask style"), order.index("Homebrew tap fast-forward push"))
        self.assertLess(order.index("Public tap cask"), order.index("Website build"))
        deploy = order.index("Cloudflare Pages deployment")
        for check in ("typecheck", "build", "size"):
            self.assertLess(order.index(f"Website {check}"), deploy)
        self.assertIn("Production homepage", order[deploy + 1:])
        self.events = []
        self.publish()
        self.assertIn("Public tap cask", self.events)
        self.assertIn("Production homepage", self.events)
        self.assertNotIn("Homebrew tap fast-forward push", self.events)
        self.assertNotIn("Website source clone", self.events)
        self.assertNotIn("Cloudflare Pages deployment", self.events)

    def test_wrong_source_asset_digest_stops_before_channel_changes(self):
        self.api["assets"][-1]["digest"] = "sha256:" + "0" * 64
        with self.assertRaisesRegex(channels.PublishChannelsError, "metadata does not match"):
            self.publish()
        self.assertNotIn("Homebrew tap clone", self.events)
        self.assertFalse(any(event.startswith("Anonymous download") for event in self.events))

    def test_extra_asset_and_draft_are_rejected(self):
        self.api["assets"].append({"name": "unexpected.dmg"})
        with self.assertRaisesRegex(channels.PublishChannelsError, "exactly the four"):
            self.publish()
        self.api["assets"].pop()
        self.api["isDraft"] = True
        with self.assertRaisesRegex(channels.PublishChannelsError, "must be published"):
            self.publish()
        self.assertNotIn("Homebrew tap clone", self.events)

    def test_anonymous_download_mismatch_stops_before_channel_changes(self):
        self.assets[self.dmg] = b"x" * len(self.assets[self.dmg])
        with self.assertRaisesRegex(channels.PublishChannelsError, "Anonymous download did not match"):
            self.publish()
        self.assertNotIn("Homebrew tap clone", self.events)

    def test_audit_failure_leaves_tap_and_site_untouched(self):
        self.failed_command = "Homebrew cask audit"
        with self.assertRaisesRegex(channels.PublishChannelsError, "audit fixture failed"):
            self.publish()
        self.assertNotIn("Homebrew tap fast-forward push", self.events)
        self.assertNotIn("Cloudflare Pages deployment", self.events)

    def test_newer_or_conflicting_tap_cask_is_preserved(self):
        for version in (self.version, "26.12.13"):
            with self.subTest(version=version):
                self.tap_cask = f'version "{version}"\n'.encode()
                with self.assertRaisesRegex(channels.PublishChannelsError, "different bytes, or a newer"):
                    self.publish()
        self.assertNotIn("Homebrew tap fast-forward push", self.events)

    def test_build_mismatch_stops_deploy_and_can_resume_after_tap_push(self):
        self.built_feed = b"unexpected"
        with self.assertRaisesRegex(channels.PublishChannelsError, "built appcast differs"):
            self.publish()
        self.assertEqual(self.events.count("Homebrew tap fast-forward push"), 1)
        self.assertNotIn("Cloudflare Pages deployment", self.events)
        self.built_feed = self.feed
        self.publish()
        self.assertEqual(self.events.count("Homebrew tap fast-forward push"), 1)
        self.assertEqual(self.events.count("Cloudflare Pages deployment"), 1)

    def test_newer_production_feed_prevents_deploy(self):
        self.live_feed = b'{"version":"26.12.13"}'
        with self.assertRaisesRegex(channels.PublishChannelsError, "advertises a newer version"):
            self.publish()
        self.assertNotIn("Cloudflare Pages deployment", self.events)

    def test_propagating_deployment_is_verified_without_redeploy(self):
        self.publish()
        self.live_homepage = b"old page"
        with self.assertRaisesRegex(channels.PublishChannelsError, "verification is pending"):
            self.publish()
        self.assertEqual(self.events.count("Cloudflare Pages deployment"), 1)
        self.live_homepage = self.homepage
        self.publish()
        self.assertEqual(self.events.count("Cloudflare Pages deployment"), 1)

    def test_public_reads_reject_unexpected_https_hosts_and_plain_http(self):
        for url in ("http://github.com/file", "https://github.com:8443/file", "https://other.test/file"):
            with self.subTest(url=url), self.assertRaises(channels.PublishChannelsError):
                channels.check_url(url)

    def test_failed_output_scan_blocks_deployment(self):
        self.failed_command = "Website secret scan"
        with self.assertRaisesRegex(channels.PublishChannelsError, "Website secret scan"):
            self.publish()
        self.assertNotIn("Cloudflare Pages deployment", self.events)


class CommandOutputTests(unittest.TestCase):
    def test_command_failure_message_does_not_include_subprocess_output(self):
        error = subprocess.CalledProcessError(1, ["tool"], output=b"credential", stderr=b"secret")
        with patch.object(channels.subprocess, "run", side_effect=error):
            with self.assertRaisesRegex(channels.PublishChannelsError, r"^Release fixture failed \(exit 1\)\.$"):
                channels.run("Release fixture", Path("/"), "tool")


if __name__ == "__main__":
    unittest.main()
