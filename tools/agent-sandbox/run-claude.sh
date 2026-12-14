#!/bin/bash
# Agent entry point in a Noodle agent sandbox.
# Headless Claude Code on /work. The prompt comes from the read-only task mount; flags come from the host.
# ANTHROPIC_API_KEY here is a placeholder: the proxy's gateway swaps in the real key.
set -euo pipefail
prompt=$(cat /run/noodle/prompt.txt)
exec claude -p "$prompt" --output-format stream-json --verbose --no-session-persistence \
  --strict-mcp-config --permission-mode bypassPermissions \
  --append-system-prompt-file /opt/noodle-agent/sandbox-note.md "$@"
