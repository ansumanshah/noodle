"""Release driver tests with temporary files and no live release commands."""

import base64
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import plistlib
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import publish


SOURCE = "a" * 40
CANDIDATE = "b" * 40
UPSTREAM = "c" * 40
OLDER = "d" * 40
KEY = "fixture update key"


def metadata(version="26.12.12", build="21"):
    return plistlib.dumps({
        "CFBundleVersion": build, "CFBundleShortVersionString": version,
        "NoodleUpdatePublicKey": "fixture public key",
    })


def write(root, name, content):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content if isinstance(content, bytes) else content.encode())
    return path


class FakePublisher(publish.Publisher):
    def __init__(self, root):
        write(root, publish.PLIST, metadata())
        write(root, Path("docs/releases") / "26.12.12.md", "# Noodle 26.12.12 beta\n\nFixture")
        write(root, publish.SITE, f"""
export const siteConfig = {{
  release: {{
    version: '26.12.12',
    url: '{publish.GITHUB}/releases/download/v26.12.12/Noodle-26.12.12.dmg',
    notes: '{publish.GITHUB}/releases/tag/v26.12.12',
  }},
}};
""")
        super().__init__(root)
        self.env["NOODLE_UPDATE_KEY_FILE"] = KEY
        self.head = SOURCE
        self.upstream = UPSTREAM
        self.remote_tagged = False
        self.local_tag = None
        self.published = False
        self.dirty = False
        self.workflow_failure = ""
        self.workflow_sha = CANDIDATE
        self.no_workflow_runs = False
        self.stale_version = False
        self.stale_build = False
        self.bad_push_url = False
        self.fail_label = None
        self.calls = []

    def pins(self):
        out = Path("build/release") / self.version
        dmg = write(self.root, out / self.dmg, b"fixture dmg")
        archive = write(self.root, out / "arm64" / self.zip, b"fixture zip")
        write(self.root, publish.CASK,
              f'  version "{self.version}"\n  sha256 "{publish.digest(dmg)}"\n')
        write(self.root, publish.FEED, json.dumps({
            "version": self.version, "build": self.build, "arch": "arm64", "url": self.archive_url,
            "signature": base64.b64encode(b"x" * 64).decode(),
            "length": archive.stat().st_size, "sha256": publish.digest(archive),
        }))
        write(self.root, publish.MANIFEST, "fixture manifest\n")

    def run(self, args, label, *, extra_env=None, **kwargs):
        self.calls.append((label, args, extra_env or {}))
        if label == self.fail_label:
            raise publish.PublishError(f"{label} failed.")
        if label == "Atomic Git push":
            self.upstream = self.head
            self.remote_tagged = True
            return ""
        if args[0] == "git":
            return self.git_response(args[1:])
        if label == "GitHub release lookup":
            return json.dumps([[{
                "tag_name": self.tag, "draft": False, "prerelease": False,
                "assets": [{"name": name, "state": "uploaded", "size": 5} for name in self.assets],
            }]] if self.published else [[]])
        if label.startswith("GitHub workflow"):
            if self.no_workflow_runs:
                return "[]"
            conclusion = "failure" if args[args.index("--workflow") + 1] == self.workflow_failure else "success"
            return json.dumps([{"status": "completed", "conclusion": conclusion, "headSha": self.workflow_sha}])
        if label == "Update signing key check":
            self.assert_fixture_key(args)
            return "fixture public key"
        if label == "Signed app build":
            write(self.root, "build/Noodle.app/Contents/Info.plist", metadata())
        if label == "Signed update feed":
            self.pins()
        if label == "GitHub release creation":
            self.published = True
        return ""

    @staticmethod
    def assert_fixture_key(args):
        assert args == ("swift", "scripts/update-sign.swift", "public", KEY), args

    def git_response(self, args):
        command = args[0]
        if command == "symbolic-ref":
            return "main"
        if command == "status":
            return "?? unrelated" if self.dirty else ""
        if command == "remote":
            return "https://token@example.invalid" if self.bad_push_url and "--push" in args else publish.GITHUB
        if command == "ls-remote":
            previous = "26.12.30" if self.stale_version else "26.12.11"
            return f"{self.upstream}\trefs/heads/main\n{OLDER}\trefs/tags/v{previous}" + (
                f"\n{CANDIDATE}\t{self.tag_ref}" if self.remote_tagged else ""
            )
        if command == "rev-parse":
            return {
                "HEAD": self.head, "HEAD^": SOURCE, "FETCH_HEAD": self.upstream,
                "--is-shallow-repository": "false", f"{self.tag_ref}^{{commit}}": CANDIDATE,
                "--verify": self.local_tag,
            }[args[1]]
        if command == "merge-base":
            return self.upstream
        if command == "show":
            if args[1] == "-s":
                return self.subject if self.head == CANDIDATE else "feat: candidate source"
            return metadata("26.12.11", "21" if self.stale_build else "20").decode()
        if command in {"diff", "diff-tree"}:
            return "" if "--cached" in args else "\n".join(publish.PIN_PATHS)
        if command == "commit":
            self.head = CANDIDATE
        if command == "tag":
            self.local_tag = CANDIDATE
        return ""


class PublishTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.release = FakePublisher(self.root)
        self.channels = Mock()
        self.output = StringIO()
        quiet = redirect_stdout(self.output)
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)
        self.addCleanup(patch.stopall)
        patch("publish.shutil.which", return_value="/fixture/build-queue").start()

    def test_dry_run_uses_no_commands_and_does_not_show_key(self):
        before = list(self.root.rglob("*"))
        self.release.plan()
        self.assertEqual(before, list(self.root.rglob("*")))
        self.assertFalse(self.release.calls)
        self.assertNotIn(KEY, self.output.getvalue())
        self.assertIn("26.12.12 (build 21)", self.output.getvalue())

    def test_publish_requires_explicit_option(self):
        with patch.object(sys, "argv", ["publish.py", "--pub"]), self.assertRaises(SystemExit) as result:
            with patch("sys.stderr", StringIO()):
                publish.main()
        self.assertEqual(result.exception.code, 2)

    def test_publish_orders_checks_and_limits_mutations(self):
        self.release.publish(self.channels)
        commands = {label: (i, args, env) for i, (label, args, env) in enumerate(self.release.calls)}
        self.assertEqual(commands["Release gate (see build/gate/summary.txt)"][1], ("just", "gate"))
        self.assertLess(commands["Public source and history check"][0],
                        commands["App and DMG notarization"][0])
        self.assertEqual(commands["Candidate source and history check"][2]["NOODLE_PRIVACY_BASE"], UPSTREAM)
        self.assertEqual(commands["Signed app build"][1][0], "/fixture/build-queue")
        self.assertEqual(commands["App and DMG notarization"][2]["NOODLE_CONFIRM_NOTARIZE"], "1")
        self.assertEqual(commands["Git commit"][1][-len(publish.PIN_PATHS):], publish.PIN_PATHS)
        self.assertIn("--signoff", commands["Git commit"][1])
        push = commands["Atomic Git push"][1]
        self.assertIn("--atomic", push)
        self.assertIn("--no-follow-tags", push)
        self.assertNotIn("--force", push)
        self.assertEqual(push[-2:], (f"{CANDIDATE}:refs/heads/main",
                                     "refs/tags/v26.12.12:refs/tags/v26.12.12"))
        self.assertEqual(commands["GitHub release preflight"][2], {})
        for workflow in publish.WORKFLOWS:
            index, args, _ = commands[f"GitHub workflow {workflow}"]
            self.assertIn(CANDIDATE, args)
            self.assertLess(index, commands["GitHub release creation"][0])
        self.assertEqual(commands["GitHub release creation"][2], {"NOODLE_CONFIRM_PUBLISH": "1"})
        self.channels.assert_called_once_with(self.root, "26.12.12", CANDIDATE)

    def test_environment_cannot_dry_run_gate_or_reuse_development_artifacts(self):
        with patch.dict("os.environ", {
            "GATE_DRY": "1", "GATE_SELECT": "1", "GATE_VM_POOL": "1", "GATE_PERF": "0",
            "STEPS": "one step", "NOODLE_BIN_DIR": "/tmp/binaries", "NOODLE_CONFIRM_PUBLISH": "1",
            "NOODLE_CONFIRM_NOTARIZE": "1", "NOODLE_VERSION": "1.2.3", "E2E_SKIP_FILE": "skip",
        }):
            env = publish.Publisher(self.root).env
        for flag in ("GATE_DRY", "GATE_SELECT", "GATE_VM_POOL"):
            self.assertEqual(env[flag], "0")
        self.assertEqual(env["GATE_PERF"], "1")
        self.assertEqual(env["NOODLE_VERSION"], "26.12.12")
        for name in ("STEPS", "NOODLE_BIN_DIR", "NOODLE_CONFIRM_PUBLISH",
                     "NOODLE_CONFIRM_NOTARIZE", "E2E_SKIP_FILE"):
            self.assertNotIn(name, env)

    def test_refuses_dirty_stale_mismatched_or_unreviewed_input_before_building(self):
        for field, expected in [
            ("dirty", "working tree"),
            ("stale_version", "version is stale"),
            ("stale_build", "must exceed"),
            ("bad_push_url", "canonical"),
        ]:
            with self.subTest(field=field), patch.object(self.release, field, True):
                with self.assertRaisesRegex(publish.PublishError, expected):
                    self.release.publish(self.channels)
        write(self.root, publish.SITE, "// stale site")
        with self.assertRaisesRegex(publish.PublishError, "website release"):
            self.release.publish(self.channels)
        self.assertFalse(any("gate" in label for label, _, _ in self.release.calls))
        self.channels.assert_not_called()

    def test_privacy_gate_and_verify_failures_block_push(self):
        for label in ("Public source and history check", "Release gate (see build/gate/summary.txt)",
                      "Release artifact verification", "Candidate source and history check"):
            with self.subTest(label=label):
                self.release.calls.clear()
                self.release.head = SOURCE
                self.release.fail_label = label
                with self.assertRaises(publish.PublishError):
                    self.release.publish(self.channels)
                labels = [call[0] for call in self.release.calls]
                self.assertNotIn("Atomic Git push", labels)
                if label in ("Public source and history check", "Release gate (see build/gate/summary.txt)"):
                    self.assertNotIn("App and DMG notarization", labels)
        self.channels.assert_not_called()

    def test_ci_failure_stale_sha_and_timeout_block_release_creation(self):
        self.release.pins()
        self.release.head = self.release.upstream = self.release.local_tag = CANDIDATE
        self.release.remote_tagged = True
        for states, error in [
            ({"workflow_failure": "website.yml"}, "did not pass"),
            ({"workflow_sha": OLDER}, "another commit"),
            ({"no_workflow_runs": True}, "Timed out"),
        ]:
            with self.subTest(error=error):
                self.release.calls.clear()
                with patch.multiple(self.release, **states), patch("publish.WAIT_SECONDS", 10):
                    with patch("publish.time.monotonic", side_effect=range(200)), patch("publish.time.sleep"):
                        with self.assertRaisesRegex(publish.PublishError, error):
                            self.release.publish(self.channels)
                self.assertNotIn("GitHub release creation", [call[0] for call in self.release.calls])
        self.channels.assert_not_called()

    def test_does_not_rebuild_pinned_candidate_or_recreate_published_release(self):
        self.release.pins()
        self.release.head = self.release.local_tag = CANDIDATE
        self.release.publish(self.channels)
        first_labels = [call[0] for call in self.release.calls]
        self.assertIn("Atomic Git push", first_labels)
        self.assertIn("GitHub release creation", first_labels)
        self.assertNotIn("Signed app build", first_labels)
        (self.root / "build/release" / self.release.version / self.release.dmg).unlink()
        self.release.calls.clear()
        self.release.publish(self.channels)
        labels = [call[0] for call in self.release.calls]
        self.assertNotIn("Signed app build", labels)
        self.assertNotIn("GitHub release creation", labels)
        self.assertNotIn("Atomic Git push", labels)
        self.assertEqual(self.channels.call_count, 2)

    def test_command_failure_does_not_echo_stderr_or_command_arguments(self):
        failed = subprocess.CompletedProcess([KEY], 1, stdout=KEY.encode(), stderr=KEY.encode())
        runner = publish.Publisher(self.root)
        with patch("publish.subprocess.run", return_value=failed):
            with self.assertRaisesRegex(publish.PublishError, "^Safe operation failed \\(exit 1\\).$"):
                runner.run((KEY,), "Safe operation")


if __name__ == "__main__":
    unittest.main()
