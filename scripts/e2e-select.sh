#!/usr/bin/env bash
# Which e2e areas (tests/e2e/<area>.sh) a change needs. Prints `all`, `none`, or the areas one per line.
# Callers treat a failure or empty output as `all`.
# Usage: scripts/e2e-select.sh [base]   compares the working tree, untracked files included, with base.
#        scripts/e2e-select.sh --paths  reads repo paths on stdin instead of asking git.
#        scripts/e2e-select.sh --check  checks the table below names real areas and resolves sample paths.
# A missing or unknown base, a path no rule matches, or a rule saying `all` runs every area.
set -euo pipefail
cd "$(dirname "$0")/.."

# Extended regex on the repo path, then the areas it needs. Every rule a path matches counts.
# Shared plumbing (containers, guest client, VM, API core, state, NoodleCore) is left out on purpose: it runs all.
# Paths every container goes through (streams, image layers, networking) say `all` outright.
rules=$(cat <<'EOF'
^docs/architecture/protocol.md$                                   all
^\.github/workflows/ci\.yml$                                      all
^\.github/actions/                                                all
^(docs|website|bench|packaging|\.github)/                         none
^[^/]+\.md$|^\.(swiftlint\.yml|gitleaks\.toml|gitignore)$|^hk\.pkl$  none
^SOURCE-MANIFEST[.]sha256$|^scripts/(privacy|public_source|publish|publish_channels)[.]py$|^tests/test_(privacy|publish|publish_channels)[.]py$  none
^app/                                                             none
^tests/(NoodleCoreTests|NoodleEngineTests|NoodleDataTests)/                       none
^tests/(machines|setup|first-command-start|wake|memory|update|tools|runners|models|cli-status|names|names-host|models-imports|source-preview|app-shards|release-gate|recovery|ci-base)\.sh$  none
^scripts/(release|release-gate|ci-base|ci-changes|e2e-select|gen-notice|gen-cli-docs\.py|preview-source|check-doc-refs|test-app-shards|capture-site-shots|make-app|clean-test-homes)(\.sh)?$  none
^Sources/Noodle(Machine|RunnerVM)/|^guest/src/machine                        none
^Sources/NoodleCLI/Commands/Update/|^Sources/NoodleCLI/Commands/Debug/Bench|^Sources/NoodleCore/Update/  none
^Sources/NoodleEngine/HostShares/|^Sources/NoodleCore/HostShare|^guest/src/fspoke\.zig  mounts-and-volumes
^Sources/NoodleEngine/Volumes/|^guest/src/(volume|mount_path)\.zig  mounts-and-volumes
^Sources/NoodleEngine/Finder/|^Sources/NoodleAPI/Routes\+Finder|^guest/src/finder\.zig  finder-read-only-webdav
^Sources/NoodleEngine/Streams/|^guest/src/stream\.zig  all
^Sources/NoodleAPI/Routes\+(Exec|Streams)|^guest/src/attach_input\.zig  exec run-io logs logs-rotation security-and-limits
^guest/src/(bpf|devcg)\.zig                                       exec security-and-limits
^guest/src/meminfo\.zig                                           memory-reclaim
^Sources/(NoodleModels|NoodleEngine/Models)/|^Sources/NoodleAPI/(ModelRunner|Routes\+ModelRunner)|^Sources/NoodleCLI/Commands/Models/  model-workloads model-runner ai-apps
^Sources/NoodleEngine/Build/|^Sources/NoodleAPI/Routes\+Build|^guest/src/(buildkit|build_cache)\.zig|^tools/buildkit-adapter/  build build-bases platforms
^Sources/NoodleImages/|^guest/src/(layers|tar|tarfs)\.zig  all
^Sources/NoodleEngine/Images/|^Sources/NoodleAPI/Routes\+Images|^guest/src/tarindex\.zig  images platforms registry build-bases import-from-another-engine search-resume
^Sources/NoodleEngine/Networking/|^guest/src/(net|netns|netlink)\.zig  all
^Sources/NoodleAPI/Routes\+Networks|^guest/src/(dnsmsg|dnsredir|resolver|hostlo|relay_mux)\.zig  networking network-compatibility host-access connections conn-stability proxy
^Sources/NoodleCore/Proxy/                                        proxy
^Sources/NoodleCLI/Commands/Try/  try-a-project
^Sources/NoodleAgent/|^Sources/NoodleCLI/Commands/Agent/|^tools/agent-sandbox/|^tests/e2e/agent-sandbox/  agent agent-in-a-terminal
^Sources/NoodleCLI/Commands/Stacks/|^Sources/NoodleCore/GitCheckout  worktree-stacks compose
^Sources/NoodleEngine/Names/|^Sources/NoodleCLI/Commands/Names/|^guest/src/sshagent\.zig  local-names-and-ssh-agent host-development-processes-and-shared-names
^Sources/NoodleEngine/PublicLinks/|^Sources/NoodleAPI/Routes\+Links|^Sources/NoodleCLI/Commands/Links/  public-links
^Sources/NoodleCLI/Commands/(Kube|Kubernetes|Pods)/|^Sources/NoodleCore/KubeYAML  managed-kubernetes local-kubernetes-yaml-workloads pods
^Sources/NoodleCLI/Commands/Scan/                                 scan
^Sources/NoodleCLI/Commands/Import/|^Sources/NoodleCLI/Client/ImportEngine|^Sources/NoodleCore/Import  import-from-another-engine
^Sources/NoodleCLI/Commands/Diagnostics/|^Sources/NoodleCore/DiagnosticLogs  diagnostics
^tests/e2e/helpers\.sh$|^tests/e2e\.sh$|^tests/e2e-groups\.txt$     all
EOF
)

# areas <path>: the areas one path needs, `all` when no rule matches.
areas() {
  local re rest hit=0
  if [[ $1 =~ ^tests/e2e/([a-z0-9-]+)\.sh$ && $1 != tests/e2e/helpers.sh ]]; then echo "${BASH_REMATCH[1]}"; return; fi
  while read -r re rest; do
    [[ $1 =~ $re ]] || continue
    hit=1; [[ $rest == none ]] || tr ' ' '\n' <<<"$rest"
  done <<<"$rules"
  [[ $hit == 1 ]] || echo all
}

select_for() { # paths on stdin
  local p out
  out=$(while read -r p; do [ -z "$p" ] || areas "$p"; done | sort -u)
  if grep -qx all <<<"$out"; then echo all; elif [ -z "$out" ]; then echo none; else echo "$out"; fi
}

if [[ ${1:-} == --check ]]; then
  known=$(find tests/e2e -name '*.sh' -exec basename {} .sh \;)
  bad=$(awk '{for (i = 2; i <= NF; i++) print $i}' <<<"$rules" | grep -vxE 'all|none' | sort -u | grep -vxF "$known" || true)
  [ -z "$bad" ] || { echo "e2e-select: unknown areas in rules: $bad" >&2; exit 1; }
  expect() { local got; got=$(printf '%s\n' "${@:2}" | select_for | tr '\n' ' '); [[ $got == "$1" ]] || { echo "e2e-select: ${*:2} gave '$got', want '$1'" >&2; exit 1; }; }
  expect "none " docs/ci.md ""  app/Sources/NoodleApp/App/Relaunch.swift
  expect "none " tests/NoodleDataTests/ReadOnlyTests.swift tests/app-shards.sh tests/release-gate.sh
  expect "all " tests/NoodleDataTests/ReadOnlyTests.swift guest/src/main.zig
  expect "all " docs/architecture/protocol.md
  expect "all " .github/workflows/ci.yml
  expect "all " .github/actions/setup/action.yml
  expect "none " .github/workflows/website.yml
  expect "all " Sources/NoodleEngine/Guest/GuestClient.swift
  expect "all " some/new/path
  expect "all " "Sources/NoodleVM/x.swift " ""
  expect "mounts-and-volumes " guest/src/fspoke.zig Sources/NoodleEngine/HostShares/HostFileEvents.swift
  expect "exec security-and-limits " guest/src/bpf.zig
  expect "model-workloads " tests/e2e/model-workloads.sh
  expect "all " tests/e2e/helpers.sh
  echo "e2e-select: rules name real areas, samples resolve"
  exit 0
fi

if [[ ${1:-} == --paths ]]; then select_for; exit 0; fi
base=${1:-}
if [[ -z $base ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then echo all; exit 0; fi
{ git diff --no-renames --name-only "$base"; git ls-files --others --exclude-standard; } | select_for
