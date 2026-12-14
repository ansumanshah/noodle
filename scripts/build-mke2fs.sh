#!/usr/bin/env bash
# Build the pinned upstream e2fsprogs tools for the macOS host: mke2fs formats new disks;
# e2fsck and tune2fs are used only by `noodle migrate-disk` on a private copy.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=1.47.4
sha=da274408bebbfd13a5a2fc3cfc66e3ffff17c48534673aa67f88d49b99123b96
out="$root/build/tools/e2fsprogs-$version"
archive="$root/build/tools/e2fsprogs-$version.tar.gz"
cache_root=${NOODLE_CACHE:-$HOME/Library/Caches/noodle}
script_key=$(shasum -a 256 "${BASH_SOURCE[0]}" | awk '{print $1}')
mcache="$cache_root/e2fsprogs/$script_key"
mkdir -p "$root/build/tools"

clone_file() { cp -c -f "$1" "$2" 2>/dev/null || cp -f "$1" "$2"; }
have_tools() {
  local d=$1
  [[ -x $d/mke2fs && -x $d/e2fsck && -x $d/tune2fs && -f $d/mke2fs.conf && -f $d/NOTICE ]]
}
have_archive() { [[ -f $1 && $(shasum -a 256 "$1" | awk '{print $1}') == "$sha" ]]; }

if have_tools "$out" && have_archive "$archive"; then
  exit 0
fi

if have_tools "$mcache/e2fsprogs-$version" && have_archive "$mcache/e2fsprogs-$version.tar.gz"; then
  mkdir -p "$out"
  clone_file "$mcache/e2fsprogs-$version.tar.gz" "$archive"
  for f in mke2fs e2fsck tune2fs mke2fs.conf NOTICE; do
    clone_file "$mcache/e2fsprogs-$version/$f" "$out/$f"
  done
  echo "build-mke2fs: cache hit $mcache -> $out"
  exit 0
fi

if ! have_archive "$archive"; then
  if have_archive "$mcache/e2fsprogs-$version.tar.gz"; then
    clone_file "$mcache/e2fsprogs-$version.tar.gz" "$archive"
  else
    tmp=$(mktemp "${TMPDIR:-/tmp}/noodle-e2fs.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    curl --fail --silent --show-error --location --retry 3 -o "$tmp" \
      "https://mirrors.edge.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v$version/e2fsprogs-$version.tar.gz"
    [[ $(shasum -a 256 "$tmp" | awk '{print $1}') == "$sha" ]] || { echo 'build-mke2fs: SHA-256 mismatch' >&2; exit 1; }
    mv "$tmp" "$archive"
  fi
fi
if ! have_tools "$out"; then
  work=$(mktemp -d "${TMPDIR:-/tmp}/noodle-e2fs-build.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  tar -xzf "$archive" -C "$work"
  cd "$work/e2fsprogs-$version"
  ./configure --disable-nls --disable-e2initrd-helper 'MKDIR_P=mkdir -p'
  make -j4
  mkdir -p "$out"
  install -m 0755 misc/mke2fs "$out/mke2fs"
  install -m 0755 misc/tune2fs "$out/tune2fs"
  install -m 0755 e2fsck/e2fsck "$out/e2fsck"
  install -m 0644 misc/mke2fs.conf.in "$out/mke2fs.conf"
  install -m 0644 NOTICE "$out/NOTICE"
fi

if [[ ! -d $mcache ]]; then
  mkdir -p "$cache_root/e2fsprogs"
  ctmp=$(mktemp -d "$cache_root/e2fsprogs/.tmp.$script_key.XXXXXX")
  mkdir -p "$ctmp/e2fsprogs-$version"
  clone_file "$archive" "$ctmp/e2fsprogs-$version.tar.gz"
  for f in mke2fs e2fsck tune2fs mke2fs.conf NOTICE; do
    clone_file "$out/$f" "$ctmp/e2fsprogs-$version/$f"
  done
  /usr/bin/lockf -k "$cache_root/e2fsprogs/.publish.lock" bash -c '
    if [[ ! -d $2 ]]; then mv "$1" "$2"; else rm -rf "$1"; fi
  ' _ "$ctmp" "$mcache"
fi
