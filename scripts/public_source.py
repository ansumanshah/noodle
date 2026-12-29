"""One file policy for source previews, the Git index and outgoing commits."""
import fnmatch
import hashlib
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = 'SOURCE-MANIFEST.sha256'
TOP = set('''Package.swift Package.resolved app/Package.swift app/Package.resolved
LICENSE NOTICE CONTRIBUTING.md SECURITY.md README.md README.zh-CN.md CHANGELOG.md
.gitleaks.toml .gitignore justfile engine.just mise.toml'''.split())
FOLDERS = ('Sources/', 'guest/', 'tools/', 'tests/', 'Resources/', 'scripts/',
           'app/Sources/', 'app/Resources/', 'app/tests/', 'website/', '.github/',
           '.claude-plugin/', 'packaging/')
# Exact documentation and benchmark exceptions also control staging in fresh clones.
RULES = (ROOT / '.gitignore').read_text().splitlines()
REVIEWED = {r[2:] for r in RULES if r.startswith(('!/docs/', '!/bench/')) and '*' not in r}
EXCLUDE = [r.casefold() for r in RULES if r and r[0] not in '#!/' and '/' not in r]
EXCLUDE += ['.git', 'dist', '.astro', 'out', '.swiftpm', 'xcuserdata', 'deriveddata']


def git(*args, data=None):
    r = subprocess.run(['git', *args], cwd=ROOT, input=data, capture_output=True)
    if r.returncode:
        raise SystemExit('Cannot read the requested Git tree. Fetch the full history and retry.')
    return r.stdout


def validate(name):
    parts = name.split('/')
    if (any(part in ('', '.', '..') or '\\' in part for part in parts)
            or not name.isprintable()):
        raise SystemExit('Unsafe path in the source tree.')
    if name == MANIFEST:
        return
    if not (name in TOP or name.startswith(FOLDERS) or name in REVIEWED or
            re.fullmatch(r'docs/releases/\d{2}\.\d{1,2}\.\d+\.md', name)):
        raise SystemExit('File outside the public source policy. Review the staged paths.')
    for part in parts:
        if part == 'build' or any(fnmatch.fnmatchcase(part.casefold(), rule) for rule in EXCLUDE):
            raise SystemExit('Private or generated file in the source tree.')
    if name in ('tools/buildkit-adapter/buildkit-adapter', 'website/.source'):
        raise SystemExit('Generated binary or website state in the source tree.')


def entries(index=False, ref='HEAD'):
    raw = git('ls-files', '-sz') if index else git('ls-tree', '-rz', '--full-tree', ref)
    for record in raw.rstrip(b'\0').split(b'\0'):
        meta, name = record.split(b'\t', 1)
        mode, second, third = meta.split()
        if mode not in (b'100644', b'100755') or (index and third != b'0'):
            raise SystemExit('Links, submodules and unresolved conflicts cannot be published.')
        path = name.decode()
        validate(path)
        yield path, second if index else third, mode == b'100755'


def hashes(items):
    return ''.join(f'{items[n]}  {n}\n' for n in sorted(items, key=PurePosixPath)).encode()


def digest(content):
    return hashlib.sha256(content).hexdigest()


def source_file(name):
    path = ROOT
    for part in name.split('/'):
        path = path / part
        if path.is_symlink():
            raise SystemExit('Refusing to follow a source link.')
    if not path.is_file():
        raise SystemExit('A tracked source file is missing.')
    return path


def write_manifest(dest=None):
    """Read only tracked files, or the exact manifest of a plain source archive."""
    archive = not (ROOT / '.git').exists()
    expected = None
    if archive:
        expected = source_file(MANIFEST).read_bytes()
        names = [line.split('  ', 1)[1] for line in expected.decode().splitlines()]
    else:
        names = [n for n, _, _ in entries(index=True) if n != MANIFEST]
    items = {}
    for name in names:
        validate(name)
        if name in items or name == MANIFEST:
            raise SystemExit('Duplicate or recursive manifest entry.')
        source = source_file(name)
        data = source.read_bytes()
        if re.search(rb'\b(?!NOODLE_PREVIEW_ALLOW_UNSET\b)[A-Z_]+_UNSET\b', data):
            raise SystemExit('Unresolved release placeholder in public source.')
        items[name] = digest(data)
        if dest:
            out = dest / name
            out.parent.mkdir(exist_ok=True, parents=True)
            out.write_bytes(data)
            out.chmod(0o755 if source.stat().st_mode & stat.S_IXUSR else 0o644)
    manifest = hashes(items)
    if expected is not None and manifest != expected:
        raise SystemExit('Archive does not match its source manifest.')
    if not dest and (ROOT / MANIFEST).is_symlink():
        raise SystemExit('Refusing to write a linked manifest.')
    ((dest or ROOT) / MANIFEST).write_bytes(manifest)
