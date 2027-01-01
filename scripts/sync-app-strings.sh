#!/bin/bash
# Refreshes app/Sources/NoodleApp/Resources/Localizable.xcstrings from the code. Idempotent: run it after adding or
# changing user-facing text. The compiler emits every localizable literal (SwiftUI and String(localized:)), then
# xcstringstool merges them into the catalog and marks keys no longer used as stale.
set -euo pipefail
cd "$(dirname "$0")/../app"
# The full compile below is half a gigabyte, so it goes away also when this is stopped half way.
[[ -n ${SYNC_FOLDER:-} ]] || exec ../scripts/with-temp-folder.sh bash -c 'SYNC_FOLDER=$TMPDIR exec ../scripts/sync-app-strings.sh'
out=$SYNC_FOLDER
# BUILD_CMD can wrap the build, for example "nice swift build". A separate scratch path forces a full compile.
mkdir -p "$out/data"
${BUILD_CMD:-swift build} --scratch-path "$out/build" \
  -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$out/data" >/dev/null
find "$out/build" -name '*.stringsdata' -path '*NoodleApp.build*' > "$out/files"
# The root package's modules whose words the app shows.
grep -lE '"source" *: *"[^"]*/Sources/Noodle(Core|Data|Models|Runners)/' "$out"/data/*.stringsdata >> "$out/files"
xargs xcrun xcstringstool sync Sources/NoodleApp/Resources/Localizable.xcstrings --stringsdata < "$out/files"
