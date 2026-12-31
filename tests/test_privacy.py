"""Exercise real Git objects and hooks without credentials, a signing key or a network."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PrivacyTests(unittest.TestCase):
    def run_cmd(self, *cmd, ok=True, env=None):
        p = subprocess.run(cmd, cwd=self.repo, env=env or self.env,
                           capture_output=True, text=True, timeout=45)
        self.assertEqual(p.returncode == 0, ok, (cmd[0], p.returncode, p.stderr[-350:]))
        return p.stdout.strip()

    def git(self, *args, **kw):
        return self.run_cmd('git', *args, **kw)

    def policy(self, *args, **kw):
        return self.run_cmd(sys.executable, '-B', 'scripts/privacy.py', *args, **kw)

    def pin(self):
        self.git('add', '-A')
        self.policy('manifest')
        self.git('add', 'SOURCE-MANIFEST.sha256')

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix='noodle-privacy-')
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(('GIT_', 'NOODLE_'))}
        self.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1', HOME=tmp.name)
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.name', 'Fixture')
        self.git('config', 'user.email', 'fixture@example.invalid')
        for n in ['.gitignore', 'scripts/public_source.py', 'scripts/privacy.py']:
            (self.repo / n).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / n, self.repo / n)
        (self.repo / '.gitleaks.toml').write_text(
            '[[rules]]\nid="demo"\ndescription="local harmless marker"\nregex="NONPUBLIC-[0-9]{5}"\n')
        (self.repo / 'README.md').write_text('Overview\n')
        self.pin()
        self.git('commit', '-qm', 'initial')
        self.env['NOODLE_PRIVACY_BASE'] = self.git('rev-parse', 'HEAD')

    def test_private_and_build_paths_in_a_fresh_clone(self):
        for name in ['.env.production', '.aws/credentials', 'docs/' + 'decisions/draft.md',
                     'docs/' + 'notes.md', 'app/.codex/config.toml', 'website/.wrangler/tmp/a',
                     '.build', 'build', 'app/.build', 'tests/testcontainers/java/build',
                     'stuff.img', 'client.p12', 'secrets.key', 'personal.sqlite', 'bench/raw.json']:
            self.git('check-ignore', '--no-index', name)
        (self.repo / 'ignore').write_text('build\n')
        self.git('config', 'core.excludesfile', str(self.repo / 'ignore'))
        self.git('config', 'core.ignorecase', 'true')
        self.git('check-ignore', '--no-index', 'Sources/NoodleEngine/Build/New.swift', ok=False)
        (self.repo / 'scripts/.env').write_text('synthetic')
        self.git('add', '-f', 'scripts/.env')
        self.policy('manifest', ok=False)
        self.policy('pre-commit', ok=False)

    def test_snapshot_uses_staged_bytes_and_rejects_stale_manifest(self):
        self.policy('install')
        self.policy('install')
        (self.repo / 'README.md').write_text('changed')
        self.git('add', 'README.md')
        self.git('commit', '-qm', 'no manifest', ok=False)
        self.pin()
        (self.repo / 'README.md').write_text('unstaged')
        self.git('commit', '-qm', 'correct index')
        self.policy('check')

    def test_setup_checks_the_scanner_and_avoids_duplicate_hooks(self):
        for name in ('justfile', 'engine.just', 'mise.toml'):
            shutil.copyfile(ROOT / name, self.repo / name)
        tools = self.repo / 'bin'
        tools.mkdir()
        mise = tools / 'mise'
        mise.write_text('#!/bin/sh\necho "$*" >> tools.log\n')
        mise.chmod(0o755)
        env = dict(self.env, PATH=str(tools) + os.pathsep + self.env['PATH'])
        scanner = tools / 'gitleaks'
        scanner.write_text('#!/bin/sh\nexit 1\n')
        scanner.chmod(0o755)
        self.run_cmd('just', 'setup', env=env, ok=False)
        self.assertFalse((self.repo / '.git/hooks/pre-commit').exists())
        self.assertFalse((self.repo / '.git/hooks/pre-push').exists())
        scanner.unlink()
        for _ in range(2):
            self.run_cmd('just', 'setup', env=env)
        self.assertEqual((self.repo / 'tools.log').read_text().splitlines(),
                         ['trust mise.toml', 'install zig go gitleaks shellcheck'] * 3)
        for event in ('pre-commit', 'pre-push'):
            hook = self.repo / '.git/hooks' / event
            self.assertTrue(os.access(hook, os.X_OK))
            self.assertEqual(hook.read_text().count('scripts/privacy.py ' + event), 1)

    def test_setup_preserves_configured_git_checks(self):
        for event, command in [
            ('pre-commit', 'python3 -B scripts/privacy.py pre-commit'),
            ('pre-push', "sh -c 'exec python3 -B scripts/privacy.py pre-push' noodle-pre-push"),
        ]:
            self.git('config', f'hook.{event}.command', command)
            self.git('config', f'hook.{event}.event', event)
        if subprocess.run(['git', 'hook', 'list', 'pre-commit'], cwd=self.repo,
                          env=self.env, capture_output=True).returncode:
            self.skipTest('Git does not support configured hooks')
        self.policy('install')
        self.assertFalse((self.repo / '.git/hooks/pre-commit').exists())
        self.assertFalse((self.repo / '.git/hooks/pre-push').exists())

    def test_untracked_source_is_excluded_and_readme_symlink_is_rejected(self):
        (self.repo / 'scripts/unreviewed.py').write_text('untracked')
        folder = self.repo / 'out'
        folder.mkdir()
        self.policy('export', str(folder))
        self.assertFalse((folder / 'scripts/unreviewed.py').exists())
        (self.repo / 'README.md').unlink()
        (self.repo / 'README.md').symlink_to('scripts/unreviewed.py')
        self.policy('manifest', ok=False)
        self.git('add', 'README.md')
        self.policy('pre-commit', ok=False)

    def test_preserves_existing_hooks_and_requires_scanner(self):
        hook = self.repo / '.git/hooks/pre-push'
        hook.write_text('existing')
        self.policy('install', ok=False)
        self.assertEqual(hook.read_text(), 'existing')
        self.assertFalse((hook.parent / 'pre-commit').exists())
        (self.repo / 'bin').mkdir()
        (self.repo / 'bin/git').symlink_to(shutil.which('git'))
        self.policy('check', env=dict(self.env, PATH=str(self.repo / 'bin')), ok=False)

    def test_deleted_private_file_blocks_real_push_to_local_remote(self):
        remote = self.repo / 'build/remote.git'
        self.git('init', '--bare', '-q', str(remote))
        self.git('remote', 'add', 'origin', str(remote))
        self.policy('install')
        self.git('push', 'origin', 'main')
        (self.repo / '.env').write_text('fixture')
        self.git('add', '-f', '.env')
        self.git('commit', '-qm', 'unreviewed', '--no-verify')
        self.git('rm', '-q', '.env')
        self.git('commit', '-qm', 'deleted')
        self.git('push', 'origin', 'main', ok=False)
        self.assertEqual(self.git('rev-parse', 'origin/main'), self.env['NOODLE_PRIVACY_BASE'])

    def test_a_nearer_path_base_forgets_removed_files_but_not_secrets(self):
        (self.repo / '.env').write_text('fixture')
        self.git('add', '-f', '.env')
        self.git('commit', '-qm', 'unreviewed')
        self.git('rm', '-q', '.env')
        self.git('commit', '-qm', 'deleted')
        self.policy('check', ok=False)
        nearer = dict(self.env, NOODLE_PRIVACY_PATHS_BASE=self.git('rev-parse', 'HEAD'))
        self.policy('check', env=nearer)
        page = self.repo / 'README.md'
        for text in ('NONPUBLIC-' + '12345', 'clean'):
            page.write_text(text)
            self.pin()
            self.git('commit', '-qm', 'page')
        nearer['NOODLE_PRIVACY_PATHS_BASE'] = self.git('rev-parse', 'HEAD')
        self.policy('check', env=nearer, ok=False)

    def test_website_secret_in_intermediate_commit_fails_scan(self):
        (self.repo / 'website').mkdir()
        page = self.repo / 'website/page.ts'
        page.write_text('NONPUBLIC-' + '12345')
        self.pin()
        self.policy('pre-commit', ok=False)
        self.git('commit', '-qm', 'unreviewed')
        page.write_text('clean')
        self.pin()
        self.git('commit', '-qm', 'fixed')
        self.policy('pre-commit')
        self.policy('check', ok=False)


if __name__ == '__main__':
    unittest.main()
