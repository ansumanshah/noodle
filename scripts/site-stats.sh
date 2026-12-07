#!/usr/bin/env bash
# Last 30 days of site counts (Workers Analytics Engine) and GitHub release downloads.
# Needs CLOUDFLARE_API_TOKEN (fnox) with Account Analytics read, and CLOUDFLARE_ACCOUNT_ID (env or fnox).
set -euo pipefail
token=${CLOUDFLARE_API_TOKEN:-$(fnox get CLOUDFLARE_API_TOKEN)}
account=${CLOUDFLARE_ACCOUNT_ID:-$(fnox get CLOUDFLARE_ACCOUNT_ID 2>/dev/null || true)}
[ -n "$account" ] || { echo "set CLOUDFLARE_ACCOUNT_ID (env or fnox)" >&2; exit 1; }

q() { # title, SQL; prints "label<TAB>count" rows
  echo "== $1"
  curl -fsS "https://api.cloudflare.com/client/v4/accounts/$account/analytics_engine/sql" \
    -H "Authorization: Bearer $token" --data "$2 FORMAT TabSeparated" | column -t -s $'\t'
}
since="timestamp > NOW() - INTERVAL '30' DAY"
q "Top models copied" "SELECT blob2, SUM(_sample_interval) FROM noodle_site_events WHERE $since AND blob1='pull_copy' GROUP BY blob2 ORDER BY 2 DESC LIMIT 15"
q "Copies by memory (GB)" "SELECT blob4, SUM(_sample_interval) FROM noodle_site_events WHERE $since AND blob1='pull_copy' GROUP BY blob4 ORDER BY 2 DESC"
q "Site downloads by asset" "SELECT blob6, SUM(_sample_interval) FROM noodle_site_events WHERE $since AND blob1='download' GROUP BY blob6 ORDER BY 2 DESC"
echo "== GitHub release downloads"
gh api repos/ansumanshah/noodle/releases --paginate \
  --jq '.[] | .tag_name as $t | .assets[] | [$t, .name, .download_count] | @tsv' | column -t -s $'\t'
