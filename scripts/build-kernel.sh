#!/usr/bin/env bash
# Build a small custom guest kernel inside Apple's `container` runtime (a Linux
# arm64 container on this Mac, so no cross compiler). Output: build/kernel/vmlinux,
# an uncompressed arm64 Image that Virtualization.framework boots.
#
#   just kernel                      # = scripts/build-kernel.sh
#   KERNEL_VERSION=6.18.70 scripts/build-kernel.sh
#   scripts/build-kernel.sh --check  # exit 0 when build/kernel/vmlinux matches its key
#
# The key (build/kernel/key) is the SHA-256 of the version, Resources/kernel (config and
# patches) and this script. A matching key skips the build; KERNEL_FORCE=1 builds anyway.
#
# Prerequisite: the container service is running (`containerctl start`, then
# `containerctl stop` when finished). The script never starts or stops it.
# KERNEL_RUNNER=docker runs the same build through the docker CLI instead (for
# example against a Noodle daemon whose approved folders include build/).
# Needs network (kernel.org tarball, apt packages) and ~6 GB of free disk, ~10 min.
#
# Verified 2026-11-06 on 6.18.60. Resources/kernel/noodle.config is the source of truth for kernel options, Resources/kernel/patches for source changes.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
version=${KERNEL_VERSION:-6.18.70}
major=${version%%.*}
out=$root/build/kernel
cache_root=${NOODLE_CACHE:-$HOME/Library/Caches/noodle}
cache=$cache_root/kernel-src
cpus=${KERNEL_JOBS:-$(sysctl -n hw.performancecores 2>/dev/null || echo 4)}

key=$( { echo "$version"; cd "$root" && shasum -a 256 Resources/kernel/noodle.config Resources/kernel/patches/*.patch scripts/build-kernel.sh; } | shasum -a 256 | cut -d' ' -f1)
kcache=$cache_root/kernel/$key
fresh() { [[ -f $out/vmlinux && $(cat "$out/key" 2>/dev/null) == "$key" ]]; }
if [[ ${1:-} == --check ]]; then fresh; exit; fi
if [[ ${KERNEL_FORCE:-0} != 1 ]] && fresh; then echo "build-kernel: $out/vmlinux is up to date (key $key)"; exit 0; fi
if [[ ${KERNEL_FORCE:-0} != 1 && -f $kcache/vmlinux ]]; then
  mkdir -p "$out"
  cp -c -f "$kcache/vmlinux" "$out/vmlinux" 2>/dev/null || cp -f "$kcache/vmlinux" "$out/vmlinux"
  if [[ -f $kcache/config ]]; then
    cp -c -f "$kcache/config" "$out/config" 2>/dev/null || cp -f "$kcache/config" "$out/config"
  fi
  echo "$key" >"$out/key"
  echo "build-kernel: cache hit $kcache -> $out/vmlinux (key $key)"
  exit 0
fi

runner=${KERNEL_RUNNER:-container}
if [ "$runner" = container ]; then
  command -v container >/dev/null || { echo "build-kernel: Apple 'container' CLI not found (mise use -g container)" >&2; exit 1; }
  container system status >/dev/null 2>&1 || { echo "build-kernel: container service is not running (containerctl start)" >&2; exit 1; }
fi
mkdir -p "$out" "$cache"

rm -f "$out/key" # a failed build must not leave a matching key beside an old vmlinux
bq=""
if [[ -z ${BUILD_QUEUE_HELD:-} ]]; then
  if command -v build-queue >/dev/null 2>&1; then bq=build-queue
  elif [[ -x $HOME/.local/bin/build-queue ]]; then bq=$HOME/.local/bin/build-queue
  fi
fi
run_build() {
  if [[ -n $bq ]]; then
    /usr/bin/lockf -k "$cache/.lock" "$bq" --solo "$@"
  else
    /usr/bin/lockf -k "$cache/.lock" "$@"
  fi
}
# shellcheck disable=SC2016  # the script body is for the guest shell
run_build "$runner" run --rm --cpus "$cpus" --memory 6g \
  --volume "$out:/out" \
  --volume "$cache:/cache" \
  --volume "$root/Resources/kernel:/cfg:ro" \
  --env "KVER=$version" --env "KMAJOR=v${major}.x" --env "JOBS=$cpus" \
  debian:stable-slim bash -euo pipefail -c '
    export DEBIAN_FRONTEND=noninteractive
    kernel_packages=(
      bc bison build-essential ca-certificates cpio curl flex
      libelf-dev libssl-dev patch perl python3 xz-utils
    )
    apt-get -qq update
    apt-get -qq -y --no-install-recommends install "${kernel_packages[@]}" >/dev/null

    base=https://cdn.kernel.org/pub/linux/kernel/$KMAJOR
    tarball=linux-$KVER.tar.xz
    cd /cache
    if [ ! -f "$tarball" ]; then curl -fsSL -o "$tarball" "$base/$tarball"; fi
    curl -fsSL "$base/sha256sums.asc" | grep " $tarball\$" > "$tarball.sha256"
    [ -s "$tarball.sha256" ] || { echo "no checksum published for $tarball" >&2; exit 1; }
    sha256sum -c "$tarball.sha256"

    rm -rf /build && mkdir /build && cd /build
    tar -xf "/cache/$tarball" --strip-components=1
    for p in /cfg/patches/*.patch; do patch -p1 --fuzz=0 < "$p"; done

    make ARCH=arm64 tinyconfig
    scripts/kconfig/merge_config.sh -m .config /cfg/noodle.config >/dev/null
    make ARCH=arm64 olddefconfig

    # Check the resolved Kconfig against the requested built-ins before compiling.
    python3 - /cfg/noodle.config .config <<"PY"
from pathlib import Path
import sys

requested = Path(sys.argv[1]).read_bytes().split(b"\n")
resolved = set(Path(sys.argv[2]).read_bytes().split(b"\n"))
missing = [entry for entry in requested
           if entry.startswith(b"CONFIG_") and entry.endswith(b"=y") and entry not in resolved]
for entry in missing:
    print("missing from .config: " + entry.decode("utf-8"))
if missing:
    print("build-kernel: kconfig dropped the options above because of unmet dependencies; fix Resources/kernel/noodle.config", file=sys.stderr)
    sys.exit(1)
forbidden = [e for e in (b"CONFIG_COREDUMP=y", b"CONFIG_UEVENT_HELPER=y") if e in resolved]
for entry in forbidden:
    print("forbidden in .config: " + entry.decode("utf-8"))
if forbidden:
    sys.exit(1)
PY

    make ARCH=arm64 -j"$JOBS" Image
    cp arch/arm64/boot/Image /out/vmlinux
    cp .config /out/config
    ls -l /out/vmlinux
  '

echo "$key" >"$out/key"
mkdir -p "$cache_root/kernel"
tmp=$(mktemp -d "$cache_root/kernel/.tmp.$key.XXXXXX")
cp -c "$out/vmlinux" "$tmp/vmlinux" 2>/dev/null || cp "$out/vmlinux" "$tmp/vmlinux"
if [[ -f $out/config ]]; then
  cp -c "$out/config" "$tmp/config" 2>/dev/null || cp "$out/config" "$tmp/config"
fi
/usr/bin/lockf -k "$cache_root/kernel/.publish.lock" bash -c '
  if [[ -d $2 ]]; then
    if [[ $3 == 1 ]]; then
      old="$2.old.$$"
      mv "$2" "$old" && mv "$1" "$2" && rm -rf "$old"
    else
      rm -rf "$1"
    fi
  else
    mv "$1" "$2"
  fi
' _ "$tmp" "$kcache" "${KERNEL_FORCE:-0}"
echo "build-kernel: $out/vmlinux ($(wc -c <"$out/vmlinux" | tr -d ' ') bytes)"
echo "build-kernel: 'just app' and tests pick it up automatically (build/kernel/vmlinux wins over the Apple kernel)."
