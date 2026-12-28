#!/bin/bash
# Agent entry point in a Noodle agent sandbox.
# Claude Code on /work. The prompt comes from the read-only task mount; flags come from the host.
# ANTHROPIC_API_KEY here is a placeholder: the proxy's gateway swaps in the real key.
set -euo pipefail
prompt=$(cat /run/noodle/prompt.txt)
shared=(--strict-mcp-config --permission-mode bypassPermissions --append-system-prompt-file /opt/noodle-agent/sandbox-note.md)

if [ "${NOODLE_INTERACTIVE:-}" = 1 ]; then
  # The home folder is new each time. Without these answers Claude Code opens its first-run setup, which needs
  # api.anthropic.com and gives up when it cannot reach it.
  printf '{"hasCompletedOnboarding":true,"theme":"dark","customApiKeyResponses":{"approved":["%s"],"rejected":[]},"projects":{"/work":{"hasTrustDialogAccepted":true,"hasCompletedProjectOnboarding":true}}}' \
    "${ANTHROPIC_API_KEY: -20}" >"$HOME/.claude.json"
  # Ctrl-Z makes Claude Code stop itself and wait for `fg`. There is no shell to type that in, so this one does it at
  # once. It also keeps Claude Code from being process 1, which cannot be stopped and would stay stuck half way.
  # `timeout` ends a session whose `noodle` is gone. It stays in the foreground so that keys and resizing work.
  # shellcheck disable=SC2016
  exec timeout --foreground -k 5 "$NOODLE_SESSION_SECONDS" sh -c '
    set -m
    claude "$@"
    code=$?
    while [ "$code" -gt 128 ] && case $(kill -l "$code") in STOP | TSTP | TTIN | TTOU) ;; *) false ;; esac; do
      fg >/dev/null
      code=$?
    done
    exit "$code"' sh "${shared[@]}" --settings '{"skipDangerousModePermissionPrompt":true}' "$@" ${prompt:+-- "$prompt"}
fi
exec claude -p "$prompt" --output-format stream-json --verbose --no-session-persistence "${shared[@]}" "$@"
