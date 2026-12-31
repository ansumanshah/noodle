"""Fail closed before publishing. Scan raw Git objects, not the filtered preview."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from public_source import MANIFEST, ROOT, digest, entries, git, hashes, validate, write_manifest


def scan(kind, *args):
    if not shutil.which('gitleaks'):
        raise SystemExit('Gitleaks is required. Install it and retry.')
    result = subprocess.run(['gitleaks', kind, '--no-banner', '--redact=100',
                             '--ignore-gitleaks-allow', '--config', ROOT / '.gitleaks.toml',
                             *args], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode:
        raise SystemExit('Secret scan failed. Inspect locally with Gitleaks and full redaction.')


def check_tree(ref='HEAD', index=False):
    """Check all file bytes, even on a shallow checkout or a website-only change."""
    with tempfile.TemporaryDirectory(prefix='noodle-tree-') as tmp:
        dest = Path(tmp)
        items = {}
        stored = None
        files = list(entries(index, ref))
        # Use the blob IDs directly. Git filters, export-ignore and working files
        # must never substitute different content for the bytes being pushed.
        with subprocess.Popen(['git', 'cat-file', '--batch'], cwd=ROOT,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as stream:
            with stream.stdin, stream.stdout:
                for name, oid, _ in files:
                    stream.stdin.write(oid + b'\n')
                    stream.stdin.flush()
                    obj, kind, size = stream.stdout.readline().split()
                    if obj != oid or kind != b'blob':
                        raise SystemExit('Missing source blob.')
                    data = stream.stdout.read(int(size))
                    if len(data) != int(size) or stream.stdout.read(1) != b'\n':
                        raise SystemExit('Incomplete source blob.')
                    if name == MANIFEST:
                        stored = data
                    else:
                        items[name] = digest(data)
                    file = dest / name
                    file.parent.mkdir(parents=True, exist_ok=True)
                    with file.open('xb') as f:
                        f.write(data)
        if stream.returncode or stored != hashes(items):
            raise SystemExit('Source manifest differs. Review staged files, run just manifest and stage the manifest.')
        scan('dir', dest)


def resolve_commit(value):
    if not re.fullmatch(r'[a-f0-9]{40}|[a-f0-9]{64}', value):
        raise SystemExit('Expected a full Git object ID.')
    return git('rev-parse', '--verify', value + '^{commit}').decode().strip()


def origin_main():
    r = subprocess.run(['git', 'rev-parse', '--verify', 'refs/remotes/origin/main'],
                       cwd=ROOT, capture_output=True)
    return r.stdout.decode().strip() if r.returncode == 0 else ''


def revisions(tip, base):
    return tip if not base or not base.strip('0') else resolve_commit(base) + '..' + tip


def check_paths(revs):
    raw = git('log', '--format=', '--raw', '-z', '-m', '--root', '--no-renames',
              '--diff-filter=ACMT', '--full-history', revs)
    fields = raw.rstrip(b'\0').split(b'\0') if raw else []
    if len(fields) % 2:
        raise SystemExit('Cannot parse the outgoing changes.')
    for meta, name in zip(fields[::2], fields[1::2]):
        if meta.split()[1] not in (b'100644', b'100755'):
            raise SystemExit('Outgoing history contains a link or submodule.')
        validate(name.decode())


def check_history(tip, base, paths_base=None):
    # Include intermediate commits and merge resolutions, even for files later deleted.
    # CI passes a nearer base for the file policy: a path already removed cannot be allowed later, a secret can.
    paths = revisions(tip, paths_base or base)
    if git('rev-list', '--max-count=1', paths):
        check_paths(paths)
    revs = revisions(tip, base)
    if git('rev-list', '--max-count=1', revs):
        scan('git', '--log-opts=' + revs + ' --full-history -m', '.')


def pre_push():
    for line in sys.stdin:
        _, oid, _, old = line.split()
        if not oid.strip('0'):
            continue
        tip = resolve_commit(oid)
        check_tree(tip)
        check_history(tip, old if old.strip('0') else origin_main())


def has_configured_hook(event):
    """Recognize active Git config hooks without writing a second hook on disk."""
    hooks = subprocess.run(['git', 'hook', 'list', '-z', event], cwd=ROOT, capture_output=True)
    if hooks.returncode:
        return False  # Older Git versions use hook files only.
    command = f'python3 -B scripts/privacy.py {event}'
    for name in hooks.stdout.decode().split('\0'):
        if not name or name == 'hook from hookdir':
            continue
        config = subprocess.run(['git', 'config', '--get', f'hook.{name}.command'],
                                cwd=ROOT, capture_output=True, text=True)
        # A configured pre-push command must discard the remote name and URL.
        expected = command if event == 'pre-commit' else f"sh -c 'exec {command}' noodle-pre-push"
        if config.returncode == 0 and config.stdout.strip() == expected:
            return True
    return False


def install_hooks():
    if all(has_configured_hook(event) for event in ('pre-commit', 'pre-push')):
        print('Git checks are already enabled.')
        return
    # Never overwrite someone else's hook or write to a shared hooksPath.
    if subprocess.run(['git', 'config', '--get', 'core.hooksPath'], cwd=ROOT,
                      stdout=subprocess.DEVNULL).returncode == 0:
        raise SystemExit('Custom Git hooks path configured. See CONTRIBUTING.md for manual integration.')
    hooks = ROOT / git('rev-parse', '--git-path', 'hooks').decode().strip()
    if hooks.is_symlink():
        raise SystemExit('Refusing to install into a linked hooks directory.')
    hooks.mkdir(exist_ok=True)
    files = {hooks / name: '#!/bin/sh\nexec python3 -B scripts/privacy.py ' + name + '\n'
             for name in ('pre-commit', 'pre-push')}
    for hook, content in files.items():
        if hook.is_symlink() or (hook.exists() and hook.read_text() != content):
            raise SystemExit('Existing Git hook preserved. See CONTRIBUTING.md for manual integration.')
    for hook, content in files.items():
        if not hook.exists():
            with hook.open('x') as f:
                f.write(content)
        hook.chmod(0o755)
    print('Installed Noodle pre-commit and pre-push checks for this clone.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['manifest', 'check', 'install', 'export', 'pre-commit', 'pre-push'])
    parser.add_argument('directory', nargs='?', type=Path)
    args = parser.parse_args()
    if args.action == 'export':
        if not args.directory or not args.directory.is_dir() or any(args.directory.iterdir()):
            parser.error('export requires a new empty directory')
        write_manifest(args.directory)
    elif args.action == 'manifest':
        write_manifest()
    elif args.action == 'install':
        install_hooks()
    elif args.action == 'pre-commit':
        check_tree(index=True)
    elif args.action == 'pre-push':
        pre_push()
    else:
        tip = git('rev-parse', 'HEAD').decode().strip()
        check_tree(tip)
        check_history(tip, os.environ.get('NOODLE_PRIVACY_BASE') or origin_main(),
                      os.environ.get('NOODLE_PRIVACY_PATHS_BASE'))
        print('Public tree, source manifest and outgoing history verified.')


if __name__ == '__main__':
    main()
