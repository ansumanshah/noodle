#!/usr/bin/env bash
# Content-addressed store for Swift engine executable products.
# Shares built products across worktrees under NOODLE_CACHE/swift/<key>.
#
#   scripts/swift-products.sh <config>          populate <bin> from cache or build
#   scripts/swift-products.sh --check <config>  exit 0 iff <bin> matches current key and product SHAs
#   scripts/swift-products.sh --stamp <config>  record current <bin> product SHAs for current key
set -euo pipefail

mode=build
config=""
for arg in "$@"; do
  case $arg in
    --check) mode=check ;;
    --stamp) mode=stamp ;;
    debug|release) config=$arg ;;
    *)
      echo "swift-products: unknown argument '$arg' (usage: swift-products.sh [--check|--stamp] <debug|release>)" >&2
      exit 2 ;;
  esac
done
if [[ -z $config ]]; then
  echo "swift-products: missing config (usage: swift-products.sh [--check|--stamp] <debug|release>)" >&2
  exit 2
fi

root=$(cd "$(dirname "$0")/.." && pwd)
cache_root=${NOODLE_CACHE:-$HOME/Library/Caches/noodle}

products=()
while IFS= read -r p; do
  [[ -z $p ]] || products+=("$p")
done < <(cd "$root" && swift package describe --type json | python3 -c "import json,sys; d=json.load(sys.stdin); print('\n'.join(p['name'] for p in d.get('products',[]) if 'executable' in p.get('type',{})))")
if [[ ${#products[@]} -eq 0 ]]; then
  echo "swift-products: no executable products found in Package.swift" >&2
  exit 1
fi

key=$(
  {
    swift --version
    printf 'config:%s\n' "$config"
    cd "$root"
    for f in Package.swift Package.resolved; do
      if [[ -f $f ]]; then
        printf 'file:%s\n' "$f"
        shasum -a 256 "$f"
      fi
    done
    if [[ -d Sources ]]; then
      while IFS= read -r f; do
        printf 'file:%s\n' "$f"
        shasum -a 256 "$f"
      done < <(LC_ALL=C find Sources -type f | LC_ALL=C sort)
    fi
  } | shasum -a 256 | awk '{print $1}'
)

bin=$(cd "$root" && swift build -c "$config" --show-bin-path)
keyfile=$bin/.noodle-products-key
scache=$cache_root/swift/$key

have_products() {
  local dir=$1 p
  for p in "${products[@]}"; do
    [[ -x $dir/$p ]] || return 1
  done
}

manifest() {
  local p
  printf '%s\n' "$key"
  for p in "${products[@]}"; do
    printf '%s  %s\n' "$(shasum -a 256 "$bin/$p" | awk '{print $1}')" "$p"
  done
}

write_keyfile() {
  local tmp_kf="$keyfile.tmp.$$"
  manifest >"$tmp_kf"
  mv -f "$tmp_kf" "$keyfile"
}

fresh() {
  [[ -f $keyfile ]] || return 1
  have_products "$bin" || return 1
  [[ $(cat "$keyfile" 2>/dev/null || true) == "$(manifest)" ]]
}

if [[ $mode == check ]]; then
  if fresh; then
    exit 0
  fi
  echo "swift-products: $config products in $bin do not match key $key" >&2
  exit 1
fi

if [[ $mode == stamp ]]; then
  if ! have_products "$bin"; then
    echo "swift-products: expected products (${products[*]}) missing in $bin" >&2
    exit 1
  fi
  write_keyfile
  exit 0
fi

# A build makes `.build/<config>` a link to its products. A restore from the cache builds nothing, and test scripts use it.
link=$root/.build/$config
if [[ $bin == */.build/out/* && ! -e $link ]]; then mkdir -p "$root/.build" && ln -sfn "out/Products/${bin##*/}" "$link"; fi

if fresh; then
  echo "swift-products: $config is up to date (key $key)"
  exit 0
fi

clone_file() { cp -c -f "$1" "$2" 2>/dev/null || cp -f "$1" "$2"; }

if have_products "$scache"; then
  mkdir -p "$bin"
  rm -f "$keyfile"
  for p in "${products[@]}"; do
    clone_file "$scache/$p" "$bin/$p"
    chmod 0755 "$bin/$p"
  done
  write_keyfile
  echo "swift-products: cache hit $scache -> $bin (key $key)"
  exit 0
fi

rm -f "$keyfile"
bq=""
if [[ -z ${BUILD_QUEUE_HELD:-} ]]; then
  if command -v build-queue >/dev/null 2>&1; then bq=build-queue
  elif [[ -x $HOME/.local/bin/build-queue ]]; then bq=$HOME/.local/bin/build-queue
  fi
fi

(
  cd "$root"
  if [[ -n $bq ]]; then
    "$bq" swift build -c "$config"
  else
    swift build -c "$config"
  fi
)

if ! have_products "$bin"; then
  echo "swift-products: expected products (${products[*]}) missing in $bin after build" >&2
  exit 1
fi

write_keyfile
mkdir -p "$cache_root/swift"
tmp=$(mktemp -d "$cache_root/swift/.tmp.$key.XXXXXX")
for p in "${products[@]}"; do
  clone_file "$bin/$p" "$tmp/$p"
done
/usr/bin/lockf -k "$cache_root/swift/.publish.lock" bash -c '
  if [[ ! -d $2 ]]; then mv "$1" "$2"; else rm -rf "$1"; fi
' _ "$tmp" "$scache"
echo "swift-products: built $config -> $bin (key $key)"
