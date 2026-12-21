# shellcheck shell=bash
# Vulnerability scans and SBOMs: `noodle scan` and `noodle sbom` with the pinned Grype and Syft. Sourced by tests/e2e.sh.

# Scan helpers run on the host. This is the supplied alpine:3.10.1 arm64 v8
# manifest. Grype 0.124.0 reports CVE-2019-14697 for it (verified by scan-finds-a-known-cve-and-fail-on-sets-the-exit-code).
E2E_SCAN_IMAGE=${E2E_SCAN_IMAGE:-docker.io/library/alpine@sha256:b206388a8e17c4a9c8e1c0d8f28dde06632dee48ac8409a6e5460280f978f593}
scan_cli() { timeout -k 5 "${E2E_SCAN_TIMEOUT:-1200}" "${NOODLE_SCAN_CLI:-$ROOT/.build/release/noodle}" "$@"; }
scan_cache_dir() {
  echo "${E2E_SCAN_CACHE:-${E2E_IMAGE_CACHE:-$ROOT/build/e2e-cache}/scans}"
}
# Once per home: cp -R onto an existing folder nests a second copy inside it (3.6 GB for the Grype database).
seed_dir() { [ ! -d "$1" ] || [ -e "$2" ] || cp -cR "$1" "$2"; }
scan_fixture() {
  has "$E2E_SCAN_IMAGE" '@sha256:'
  timeout 120 "$DOCKER" pull -q "$E2E_SCAN_IMAGE" >/dev/null
  local sc; sc=$(scan_cache_dir)
  [ ! -d "$NOODLE_HOME/tools/scanners" ] || [ ! -d "$NOODLE_HOME/cache/scans" ] || return 0   # seeded: do not hash 3.6 GB again
  # Grype refuses a database older than 5 days: fetch a new one before that.
  [ -z "$(find "$sc/READY" -mtime +3 2>/dev/null)" ] || rm -rf "$sc"
  if [ -f "$sc/READY" ] && [ -f "$sc/SHA256SUMS" ] && ( cd "$sc" && shasum -a 256 -c SHA256SUMS >/dev/null 2>&1 ); then
    mkdir -p "$NOODLE_HOME/tools" "$NOODLE_HOME/cache"
    seed_dir "$sc/tools/scanners" "$NOODLE_HOME/tools/scanners"
    seed_dir "$sc/cache/scans" "$NOODLE_HOME/cache/scans"
    # Grype looks for a newer database every 2 hours and downloads it, about 100 s: count the cached one as just checked.
    local db; for db in "$NOODLE_HOME"/cache/scans/grype/db/*/; do date -u +%Y-%m-%dT%H:%M:%SZ >"${db}last_update_check"; done
  fi
}
scan_cache_save() {
  local sc tmp; sc=$(scan_cache_dir)
  [ -f "$sc/READY" ] && return 0
  [ -d "$NOODLE_HOME/tools/scanners" ] && [ -d "$NOODLE_HOME/cache/scans" ] || return 0
  mkdir -p "$(dirname "$sc")"
  tmp="$sc.tmp.$$"; rm -rf "$tmp"; mkdir -p "$tmp/tools" "$tmp/cache"
  cp -cR "$NOODLE_HOME/tools/scanners" "$tmp/tools/scanners" 2>/dev/null || cp -R "$NOODLE_HOME/tools/scanners" "$tmp/tools/scanners"
  cp -cR "$NOODLE_HOME/cache/scans" "$tmp/cache/scans" 2>/dev/null || cp -R "$NOODLE_HOME/cache/scans" "$tmp/cache/scans"
  ( cd "$tmp" && find tools cache -type f | sort | xargs shasum -a 256 > SHA256SUMS )
  [ -f "$sc/READY" ] || rm -rf "$sc" # a save that was cut short: mv would put the new copy inside it
  [ ! -e "$sc" ] && mv "$tmp" "$sc" 2>/dev/null && touch "$sc/READY" || rm -rf "$tmp"
}
t_scan_bad_arguments_and_missing_images_fail_clearly() {
  local h="$WORK/scan-unused" msg
  mkdir -p "$h"
  NOODLE_HOME="$h" scan_cli version
  NOODLE_HOME="$h" scan_cli scan --history >"$WORK/scan-empty.json"
  eq "$(cat "$WORK/scan-empty.json")" '[]'
  [ ! -e "$h/tools/scanners" ]
  [ ! -e "$h/cache/scans" ]
  msg=$(scan_cli scan noodle-scan-missing:absent 2>&1) && return 1
  has "$msg" 'No such image'
  msg=$(scan_cli sbom noodle-scan-missing:absent 2>&1) && return 1
  has "$msg" 'No such image'
  NOODLE_HOME="$h" exit_is 2 scan_cli scan --clear-cache unexpected
}
t_scan_finds_a_known_cve_and_fail_on_sets_the_exit_code() {
  scan_fixture
  scan_cli scan "$E2E_SCAN_IMAGE" --json >"$WORK/scan.json"
  scan_cache_save
  python3 - "$WORK/scan.json" <<'PYCVE'
import json, sys
r = json.load(open(sys.argv[1]))
assert any(m['vulnerability']['id'] == 'CVE-2019-14697' for m in r['matches'])
PYCVE
  exit_is 2 scan_cli scan "$E2E_SCAN_IMAGE" --fail-on negligible --json
  exit_is 0 scan_cli scan "$E2E_SCAN_IMAGE" --json
  exit_is 2 scan_cli scan "$E2E_SCAN_IMAGE" --fail-on invalid
}
t_scan_sbom_output_is_valid_cyclonedx() {
  scan_fixture
  scan_cli sbom "$E2E_SCAN_IMAGE" --output "$WORK/sbom.json"
  python3 - "$WORK/sbom.json" <<'PYSBOM'
import json, sys
r = json.load(open(sys.argv[1]))
assert r['bomFormat'] == 'CycloneDX'
assert any(c['name'] == 'musl' for c in r['components'])
PYSBOM
}
t_scan_history_works_offline_and_clear_cache_resets_it() {
  scan_fixture
  scan_cli scan "$E2E_SCAN_IMAGE" --json >/dev/null
  local h="$WORK/scan-offline"
  mkdir -p "$h/scans"
  cp -R "$NOODLE_HOME/scans/history" "$h/scans/"
  NOODLE_HOME="$h" scan_cli scan --history "$E2E_SCAN_IMAGE" >"$WORK/history.json"
  python3 - "$WORK/history.json" <<'PYHISTORY'
import json, sys
r = json.load(open(sys.argv[1]))
assert r and r[-1]['result']['matches']
PYHISTORY
  [ ! -e "$h/tools" ]
  [ ! -e "$h/cache" ]
  mkdir -p "$h/cache/scans/grype/db"
  touch "$h/cache/scans/grype/db/old"
  NOODLE_HOME="$h" scan_cli scan --clear-cache
  [ ! -e "$h/cache/scans" ]
  NOODLE_HOME="$h" scan_cli scan --history "$E2E_SCAN_IMAGE" >"$WORK/history-after.json"
  cmp "$WORK/history.json" "$WORK/history-after.json"
}
t_scan_refuses_a_tampered_helper_binary() {
  scan_fixture
  # Seed the real verified helper first, then alter only a private copy.
  scan_cli scan "$E2E_SCAN_IMAGE" --json >/dev/null
  local h binary msg
  h="$NOODLE_HOME/sc-$$-$RANDOM"; mkdir -p "$h"   # short and removed with the home: socket paths cap at 104 bytes
  mkdir -p "$h/tools"
  cp -R "$NOODLE_HOME/tools/scanners" "$h/tools/"
  # Every copy: a cache seeded before a version bump still holds the old release beside the pinned one.
  binary=$(find "$h/tools/scanners" -type f -name grype | head -1)
  [ -n "$binary" ]
  [ -f "$(dirname "$binary")/verified.json" ]
  find "$h/tools/scanners" -type f -name grype -exec sh -c 'printf "\nchanged\n" >>"$1"' _ {} \;
  # Resolve the image through the real daemon without copying the full store.
  ln -s "$NOODLE_HOME/run" "$h/run"
  ln -s "$NOODLE_HOME/images.json" "$h/images.json"
  ln -s "$NOODLE_HOME/blobs" "$h/blobs"
  msg=$(NOODLE_HOME="$h" scan_cli scan "$E2E_SCAN_IMAGE" --json 2>&1) && return 1
  has "$msg" 'Could not verify installed grype'
}

t_scan_refuses_a_tampered_download_archive() {
  scan_fixture
  local h payload="$WORK/scan-archive-payload" msg
  h="$NOODLE_HOME/sc-$$-$RANDOM"; mkdir -p "$h"   # short and removed with the home: socket paths cap at 104 bytes
  mkdir -p "$payload"
  # A valid tar containing an executable must fail its archive hash before extraction.
  printf '#!/bin/sh\ntouch "%s"\n' "$h/executed" >"$payload/grype"
  chmod +x "$payload/grype"
  /usr/bin/tar -czf "$WORK/tampered-grype.tar.gz" -C "$payload" grype
  ln -s "$NOODLE_HOME/run" "$h/run"
  ln -s "$NOODLE_HOME/images.json" "$h/images.json"
  ln -s "$NOODLE_HOME/blobs" "$h/blobs"
  msg=$(NOODLE_HOME="$h" NOODLE_SCAN_TOOL_ARCHIVE="$WORK/tampered-grype.tar.gz" scan_cli scan "$E2E_SCAN_IMAGE" --json 2>&1) && return 1
  has "$msg" 'SHA-256 mismatch for grype_0.124.0_darwin_arm64.tar.gz'
  [ ! -e "$h/tools/scanners/grype-0.124.0" ]
  [ ! -e "$h/executed" ]
  [ ! -e "$h/cache/scans" ]
}
