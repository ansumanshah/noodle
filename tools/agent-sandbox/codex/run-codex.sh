#!/bin/bash
# Agent entry point in a Noodle agent sandbox: Codex on /work.
# The prompt comes from the read-only task mount; the model and other flags come from the host.
# OPENAI_API_KEY here is a placeholder: the proxy's gateway swaps in the real key.
set -euo pipefail
here=/opt/noodle-agent
mkdir -p "$HOME/.codex"
# A line before the first [table] belongs to the top of the file. JSON strings are TOML strings too.
{ printf 'developer_instructions = %s\n' "$(node -p 'JSON.stringify(require("fs").readFileSync(process.argv[1], "utf8"))' "$here/sandbox-note.md")"
  cat "$here/codex.toml"; } >"$HOME/.codex/config.toml"
# The container is the sandbox, so Codex's own is off. Strict: a setting it no longer knows must not be skipped silently.
exec codex exec --json --strict-config --ephemeral --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox "$@" - </run/noodle/prompt.txt
