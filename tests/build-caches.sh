#!/usr/bin/env bash
# Smoke tests for NOODLE_CACHE sharing across worktrees (no real kernel or Swift build).
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/noodle-build-caches.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

export NOODLE_CACHE="$tmp/cache"
export BUILD_QUEUE_HELD=slot

fail() { echo "FAIL: $*" >&2; exit 1; }

# --------------------------------------------------------------------------- 1. kernel hit / miss / force
krepo="$tmp/krepo"
mkdir -p "$krepo/Resources/kernel/patches" "$krepo/scripts" "$tmp/bin"
printf 'CONFIG_INIT=y\n' >"$krepo/Resources/kernel/noodle.config"
printf 'patch\n' >"$krepo/Resources/kernel/patches/01.patch"
cp "$repo/scripts/build-kernel.sh" "$krepo/scripts/build-kernel.sh"
chmod +x "$krepo/scripts/build-kernel.sh"

cat >"$tmp/bin/fake-runner" <<EOF
#!/usr/bin/env bash
set -euo pipefail
out=""
while [ \$# -gt 0 ]; do
  case \$1 in
    --volume)
      case \$2 in
        *:/out) out=\${2%:/out} ;;
      esac
      shift 2 ;;
    *) shift ;;
  esac
done
[ -n "\$out" ] || exit 99
count_file="$tmp/kernel-builds"
count=\$(cat "\$count_file" 2>/dev/null || echo 0)
echo \$((count + 1)) >"\$count_file"
printf 'fake-vmlinux-%s\n' "\$((count + 1))" >"\$out/vmlinux"
printf 'CONFIG_INIT=y\n' >"\$out/config"
EOF
chmod +x "$tmp/bin/fake-runner"

KERNEL_RUNNER="$tmp/bin/fake-runner" bash "$krepo/scripts/build-kernel.sh" >/dev/null
[ "$(cat "$tmp/kernel-builds")" = "1" ] || fail "kernel miss did not build"
KERNEL_RUNNER="$tmp/bin/fake-runner" bash "$krepo/scripts/build-kernel.sh" --check || fail "kernel --check failed after build"

rm -rf "$krepo/build/kernel"
KERNEL_RUNNER="$tmp/bin/fake-runner" bash "$krepo/scripts/build-kernel.sh" >/dev/null
[ "$(cat "$tmp/kernel-builds")" = "1" ] || fail "kernel cache hit unexpectedly rebuilt"
[ -f "$krepo/build/kernel/vmlinux" ] || fail "kernel cache hit did not populate build/kernel/vmlinux"
KERNEL_RUNNER="$tmp/bin/fake-runner" bash "$krepo/scripts/build-kernel.sh" --check || fail "kernel --check failed after cache hit"

KERNEL_FORCE=1 KERNEL_RUNNER="$tmp/bin/fake-runner" bash "$krepo/scripts/build-kernel.sh" >/dev/null
[ "$(cat "$tmp/kernel-builds")" = "2" ] || fail "KERNEL_FORCE=1 did not rebuild"
echo "PASS: kernel hit/miss/force"

# --------------------------------------------------------------------------- 2. tools hit
trepo="$tmp/trepo"
mkdir -p "$trepo/scripts"
for f in docker-compose docker-buildx docker-model docker-bin; do
  printf 'fake-%s\n' "$f" >"$tmp/$f"
done
compose_sha=$(shasum -a 256 "$tmp/docker-compose" | awk '{print $1}')
buildx_sha=$(shasum -a 256 "$tmp/docker-buildx" | awk '{print $1}')
model_sha=$(shasum -a 256 "$tmp/docker-model" | awk '{print $1}')

sed -e "s/^COMPOSE_SHA256=.*/COMPOSE_SHA256=$compose_sha/" \
    -e "s/^BUILDX_SHA256=.*/BUILDX_SHA256=$buildx_sha/" \
    -e "s/^MODEL_SHA256=.*/MODEL_SHA256=$model_sha/" \
    "$repo/scripts/fetch-tools.sh" >"$trepo/scripts/fetch-tools.sh"
chmod +x "$trepo/scripts/fetch-tools.sh"

tkey=$(shasum -a 256 "$trepo/scripts/fetch-tools.sh" | awk '{print $1}')
docker_ver=$(sed -n 's/^DOCKER_VERSION=//p' "$trepo/scripts/fetch-tools.sh" | head -n 1)
tcache="$NOODLE_CACHE/tools/$tkey"
mkdir -p "$tcache/cli-plugins"
cp "$tmp/docker-bin" "$tcache/docker"
chmod +x "$tcache/docker"
: >"$tcache/.docker-$docker_ver"
for f in docker-compose docker-buildx docker-model; do
  cp "$tmp/$f" "$tcache/cli-plugins/$f"
  chmod +x "$tcache/cli-plugins/$f"
done

cat >"$tmp/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl should not be called on tools cache hit" >&2
exit 98
EOF
chmod +x "$tmp/bin/curl"

PATH="$tmp/bin:$PATH" bash "$trepo/scripts/fetch-tools.sh" >/dev/null
[ -x "$trepo/build/tools/docker" ] || fail "tools hit missing docker"
[ -x "$trepo/build/tools/cli-plugins/docker-compose" ] || fail "tools hit missing docker-compose"
[ -x "$trepo/build/tools/cli-plugins/docker-buildx" ] || fail "tools hit missing docker-buildx"
[ -x "$trepo/build/tools/cli-plugins/docker-model" ] || fail "tools hit missing docker-model"
echo "PASS: tools cache hit"

# --------------------------------------------------------------------------- 3. swift-products key, hit, --check
srepo="$tmp/srepo"
mkdir -p "$srepo/scripts" "$srepo/Sources/NoodleCore"
printf '// package\n' >"$srepo/Package.swift"
printf '{}\n' >"$srepo/Package.resolved"
printf 'let x = 1\n' >"$srepo/Sources/NoodleCore/A.swift"
cp "$repo/scripts/swift-products.sh" "$srepo/scripts/swift-products.sh"
chmod +x "$srepo/scripts/swift-products.sh"

cat >"$tmp/bin/swift" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [ "\${1:-}" = "--version" ]; then
  echo "Apple Swift version 6.2"
  exit 0
fi
if [ "\${1:-}" = "package" ] && [ "\${2:-}" = "describe" ]; then
  cat <<'JSON'
{"products":[
  {"name":"noodled","type":{"executable":null}},
  {"name":"noodle","type":{"executable":null}},
  {"name":"noodle-machine","type":{"executable":null}},
  {"name":"noodle-runner-vm","type":{"executable":null}},
  {"name":"noodle-computer","type":{"executable":null}},
  {"name":"noodle-database","type":{"executable":null}},
  {"name":"NoodleCore","type":{"library":["automatic"]}}
]}
JSON
  exit 0
fi
if [ "\${1:-}" = "build" ]; then
  cfg=""
  show=0
  shift
  while [ \$# -gt 0 ]; do
    case \$1 in
      -c) cfg=\$2; shift 2 ;;
      --show-bin-path) show=1; shift ;;
      *) shift ;;
    esac
  done
  bin="\$PWD/.build/\$cfg"
  if [ "\$show" = 1 ]; then
    echo "\$bin"
    exit 0
  fi
  count_file="$tmp/swift-builds"
  count=\$(cat "\$count_file" 2>/dev/null || echo 0)
  echo \$((count + 1)) >"\$count_file"
  mkdir -p "\$bin"
  for p in noodled noodle noodle-machine noodle-runner-vm noodle-computer noodle-database; do
    printf '#!/bin/sh\necho %s\n' "\$p" >"\$bin/\$p"
    chmod +x "\$bin/\$p"
  done
  exit 0
fi
exit 97
EOF
chmod +x "$tmp/bin/swift"

PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" debug >/dev/null
[ "$(cat "$tmp/swift-builds")" = "1" ] || fail "swift miss did not build"
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" --check debug || fail "swift --check failed after build"

rm -rf "$srepo/.build"
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" debug >/dev/null
[ "$(cat "$tmp/swift-builds")" = "1" ] || fail "swift cache hit unexpectedly rebuilt"
[ -x "$srepo/.build/debug/noodle-runner-vm" ] || fail "swift cache hit missing noodle-runner-vm"
[ -x "$srepo/.build/debug/noodle-computer" ] || fail "swift cache hit missing noodle-computer"
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" --check debug || fail "swift --check failed after cache hit"

# Edit-build-revert simulation: overwrite a binary without updating keyfile -> --check must fail.
printf '#!/bin/sh\necho stale\n' >"$srepo/.build/debug/noodled"
chmod +x "$srepo/.build/debug/noodled"
if PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" --check debug 2>/dev/null; then
  fail "swift --check should fail when binary SHA mismatches keyfile"
fi
# Re-running swift-products.sh restores from cache and passes --check again.
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" debug >/dev/null
[ "$(cat "$tmp/swift-builds")" = "1" ] || fail "swift should restore from cache on binary mismatch"
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" --check debug || fail "swift --check failed after restore"

# Atomic publish: pre-existing cache dir must not get .tmp moved inside it.
kdir=$(find "$NOODLE_CACHE/kernel" -mindepth 1 -maxdepth 1 -type d | head -n 1)
mkdir -p "$kdir/.tmp.test"
mv "$kdir/.tmp.test" "$tmp/tmp_publish"
/usr/bin/lockf -k "$NOODLE_CACHE/kernel/.publish.lock" bash -c '
  if [[ ! -d $2 ]]; then mv "$1" "$2"; else rm -rf "$1"; fi
' _ "$tmp/tmp_publish" "$kdir"
[ ! -d "$tmp/tmp_publish" ] || fail "atomic publish did not discard losing tmp"
[ ! -d "$kdir/tmp_publish" ] || fail "atomic publish moved tmp inside existing target"

printf 'let x = 2\n' >"$srepo/Sources/NoodleCore/A.swift"
if PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" --check debug 2>/dev/null; then
  fail "swift --check should fail when Sources file changes"
fi
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" debug >/dev/null
[ "$(cat "$tmp/swift-builds")" = "2" ] || fail "swift did not rebuild after Sources change"
PATH="$tmp/bin:$PATH" bash "$srepo/scripts/swift-products.sh" --check debug || fail "swift --check failed after rebuild"
echo "PASS: swift-products hit/miss/check"

# --------------------------------------------------------------------------- 4. mke2fs cache hit
mrepo="$tmp/mrepo"
mkdir -p "$mrepo/scripts"
cp "$repo/scripts/build-mke2fs.sh" "$mrepo/scripts/build-mke2fs.sh"
chmod +x "$mrepo/scripts/build-mke2fs.sh"
mver=$(sed -n 's/^version=//p' "$mrepo/scripts/build-mke2fs.sh" | head -n 1)
printf 'fake-e2fs-archive\n' >"$tmp/e2fs.tar.gz"
msha=$(shasum -a 256 "$tmp/e2fs.tar.gz" | awk '{print $1}')
sed -i.bak "s/^sha=.*/sha=$msha/" "$mrepo/scripts/build-mke2fs.sh" && rm -f "$mrepo/scripts/build-mke2fs.sh.bak"
mkey=$(shasum -a 256 "$mrepo/scripts/build-mke2fs.sh" | awk '{print $1}')
mcache="$NOODLE_CACHE/e2fsprogs/$mkey"
mkdir -p "$mcache/e2fsprogs-$mver"
cp "$tmp/e2fs.tar.gz" "$mcache/e2fsprogs-$mver.tar.gz"
for f in mke2fs e2fsck tune2fs; do
  printf '#!/bin/sh\necho %s\n' "$f" >"$mcache/e2fsprogs-$mver/$f"
  chmod +x "$mcache/e2fsprogs-$mver/$f"
done
printf '[defaults]\n' >"$mcache/e2fsprogs-$mver/mke2fs.conf"
printf 'GPL\n' >"$mcache/e2fsprogs-$mver/NOTICE"

PATH="$tmp/bin:$PATH" bash "$mrepo/scripts/build-mke2fs.sh" >/dev/null
[ -x "$mrepo/build/tools/e2fsprogs-$mver/mke2fs" ] || fail "mke2fs cache hit missing mke2fs"
[ -f "$mrepo/build/tools/e2fsprogs-$mver.tar.gz" ] || fail "mke2fs cache hit missing archive"
echo "PASS: mke2fs cache hit"
