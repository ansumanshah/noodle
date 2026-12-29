#!/usr/bin/env bash
# Export tracked working files, or recheck the manifest of a plain source archive.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [[ $# != 1 || -e $1 || -L $1 ]]; then
  echo "usage: $0 <new-directory> (destination must not exist)" >&2
  exit 2
fi
mkdir -p "$(dirname "$1")"
mkdir "$1"
dest=$(cd "$1" && pwd)
python3 -B "$root/scripts/privacy.py" export "$dest"
bash "$dest/scripts/gen-notice.sh" --check
bash "$dest/scripts/check-doc-refs.sh" "$dest"
