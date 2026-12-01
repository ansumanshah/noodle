#!/usr/bin/env bash
# Measure one Dockerfile: cold build, cached rebuild, rebuild after a one-line edit, image size, layers, user, base.
# Usage: measure.sh [-f Dockerfile] [-t name:tag] [--target stage] [--edit source-file] [context]
# --edit appends a newline to that file, rebuilds, then restores the file byte for byte.
# Prints one JSON line on stdout; build output goes to stderr. Works with any engine the docker CLI reaches
# (set DOCKER_CONTEXT or DOCKER_HOST to pick one). The cold build empties BuildKit cache mounts first, so
# before and after start equally cold.
set -euo pipefail
export LC_ALL=C

file=Dockerfile tag=measure:latest target=() stage='' context=. edit=''
while [ $# -gt 0 ]; do
  case "$1" in
    -f) file=$2; shift 2 ;;
    -t) tag=$2; shift 2 ;;
    --target) stage=$2; target=(--target "$2"); shift 2 ;;
    --edit) edit=$2; shift 2 ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) context=$1; shift ;;
  esac
done
command -v docker >/dev/null || { echo "docker CLI not found" >&2; exit 1; }
[ -f "$file" ] || { echo "no Dockerfile at $file" >&2; exit 1; }
[ -z "$edit" ] || [ -f "$edit" ] || { echo "no file at $edit" >&2; exit 1; }

now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time*1000'; }
# --load keeps the image in the local store even with a docker-container builder.
build() { DOCKER_BUILDKIT=1 docker buildx build --load -f "$file" -t "$tag" ${target[@]+"${target[@]}"} "$@" "$context" >&2; }

docker builder prune -f --filter type=exec.cachemount >/dev/null 2>&1 || true
t0=$(now_ms); build --no-cache --pull; t1=$(now_ms)
build; t2=$(now_ms)
edit_ms=null
if [ -n "$edit" ]; then
  backup=$(mktemp); cp -p "$edit" "$backup"
  echo "measure: $edit is backed up at $backup while it is edited" >&2
  trap 'cp -p "$backup" "$edit"; rm -f "$backup"' EXIT
  echo >> "$edit"; t3=$(now_ms); build; edit_ms=$(( $(now_ms) - t3 ))
  cp -p "$backup" "$edit"
fi

size=$(docker image inspect -f '{{.Size}}' "$tag")
layers=$(docker image inspect -f '{{len .RootFS.Layers}}' "$tag")
user=$(docker image inspect -f '{{.Config.User}}' "$tag")
# Base of the final stage (or of --target): the first FROM argument that is not a flag.
base=$(awk -v t="$stage" 'toupper($1)=="FROM" && (t=="" || tolower($NF)==tolower(t)) {for(i=2;i<=NF;i++) if($i !~ /^--/){b=$i; break}} END{print b}' "$file")
size_mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1e6}')

printf '{"tag":"%s","size_bytes":%s,"size_mb":%s,"layers":%s,"cold_build_ms":%s,"cached_build_ms":%s,"edit_rebuild_ms":%s,"user":"%s","base":"%s"}\n' \
  "$tag" "$size" "$size_mb" "$layers" "$((t1 - t0))" "$((t2 - t1))" "$edit_ms" "${user:-root}" "$base"
