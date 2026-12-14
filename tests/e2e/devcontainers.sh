#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: devcontainer.json through the official devcontainers CLI (run with bunx). Sourced by tests/e2e.sh; do not run directly.

DEVCONTAINERS_CLI=${DEVCONTAINERS_CLI:-@devcontainers/cli@0.92.0}

devc() { # subcommand workspace [args...]
  local sub=$1 ws=$2; shift 2
  # The workspaces live inside this repository, so the git root must not become the mount. exec needs it too, or in a plain clone (not a worktree) it runs in the git root, where the workspace files are not.
  set -- --mount-workspace-git-root false "$@"
  timeout -k 5 170 bunx "$DEVCONTAINERS_CLI" "$sub" --docker-path "$DOCKER" --workspace-folder "$ws" "$@"
}
dc_workspace() { local w; w=$(mkctx); mkdir "$w/.devcontainer"; echo from-the-mac >"$w/marker"; echo "$w"; }
dc_id() { sed -n 's/.*"containerId":"\([0-9a-f]*\)".*/\1/p'; }

t_devcontainer_image_config_comes_up_and_is_reused() {
  command -v bunx >/dev/null || skip "bunx not installed"
  local w id again; w=$(dc_workspace)
  cat >"$w/.devcontainer/devcontainer.json" <<JSON
{ "image": "$IMG", "runArgs": ["--name", "e2e-dc-image"], "containerEnv": { "DC_KIND": "image" },
  "postCreateCommand": "echo created >> post-create" }
JSON
  id=$(devc up "$w" | dc_id); nonempty "$id"
  eq "$(devc exec "$w" sh -c 'cat marker; echo $DC_KIND')" "$(printf 'from-the-mac\nimage')"
  devc exec "$w" sh -c 'echo from-the-container > reply'
  eq "$(cat "$w/reply")" from-the-container
  again=$(devc up "$w" | dc_id); eq "$again" "$id"
  # A stopped dev container is started again, not replaced, and postCreate does not rerun.
  d stop -t 1 "$id" >/dev/null
  again=$(devc up "$w" | dc_id); eq "$again" "$id"
  eq "$(cat "$w/post-create")" created
}

t_devcontainer_dockerfile_config_builds_and_uses_the_remote_user() {
  command -v bunx >/dev/null || skip "bunx not installed"
  local w; w=$(dc_workspace)
  cat >"$w/.devcontainer/Dockerfile" <<DOCKERFILE
FROM $IMG
ARG GREETING
RUN adduser -D dev && echo \$GREETING > /greeting
DOCKERFILE
  cat >"$w/.devcontainer/devcontainer.json" <<'JSON'
{ "build": { "dockerfile": "Dockerfile", "args": { "GREETING": "built" } },
  "runArgs": ["--name", "e2e-dc-dockerfile"], "remoteUser": "dev" }
JSON
  devc up "$w" >/dev/null
  eq "$(devc exec "$w" sh -c 'id -un; cat /greeting marker')" "$(printf 'dev\nbuilt\nfrom-the-mac')"
}

t_devcontainer_compose_config_reaches_the_other_service() {
  command -v bunx >/dev/null || skip "bunx not installed"
  local w; w=$(dc_workspace)
  cat >"$w/.devcontainer/compose.yaml" <<YML
name: e2e-devcontainer
services:
  app:
    image: $IMG
    command: sleep infinity
    volumes: ["..:/workspace"]
    depends_on: [web]
  web:
    image: $IMG
    command: ["sh", "-c", "while :; do echo from-web | nc -l -p 8080; done"]
YML
  cat >"$w/.devcontainer/devcontainer.json" <<'JSON'
{ "dockerComposeFile": "compose.yaml", "service": "app", "workspaceFolder": "/workspace" }
JSON
  devc up "$w" >/dev/null
  eq "$(devc exec "$w" cat marker)" from-the-mac
  wait_for 15 devc exec "$w" nc -w 2 web 8080
  eq "$(devc exec "$w" nc -w 2 web 8080)" from-web
}

t_devcontainer_features_are_built_into_the_image() {
  command -v bunx >/dev/null || skip "bunx not installed"
  local w; w=$(dc_workspace)
  mkdir "$w/.devcontainer/hello"
  cat >"$w/.devcontainer/hello/devcontainer-feature.json" <<'JSON'
{ "id": "hello", "version": "1.0.0", "options": { "greeting": { "type": "string", "default": "hi" } },
  "containerEnv": { "HELLO_FEATURE": "on" } }
JSON
  cat >"$w/.devcontainer/hello/install.sh" <<'SH'
#!/bin/sh
echo "$GREETING" > /hello
SH
  chmod +x "$w/.devcontainer/hello/install.sh"
  cat >"$w/.devcontainer/devcontainer.json" <<JSON
{ "image": "$IMG", "runArgs": ["--name", "e2e-dc-feature"], "features": { "./hello": { "greeting": "howdy" } } }
JSON
  devc up "$w" >/dev/null
  eq "$(devc exec "$w" sh -c 'cat /hello; echo $HELLO_FEATURE')" "$(printf 'howdy\non')"
}

t_devcontainer_noodle_dev_up_starts_it_and_says_how_to_attach() {
  command -v bunx >/dev/null || skip "bunx not installed"
  local cli=${NOODLE_BIN:-$(dirname "${NOODLED:-$ROOT/.build/release/noodled}")/noodle} w out
  if [ ! -x "$cli" ]; then
    [ -z "${NOODLE_BIN:-}" ] || { echo "NOODLE_BIN is missing: $cli"; return 1; }
    skip "noodle CLI not built"
  fi
  w=$(dc_workspace)
  cat >"$w/.devcontainer/devcontainer.json" <<JSON
{ "image": "$IMG", "runArgs": ["--name", "e2e-dc-devup"] }
JSON
  out=$(cd "$w" && timeout -k 5 170 "$cli" dev up)
  has "$out" "DOCKER_HOST=unix://$SOCK"
  has "$out" "Attach to Running Container"
  eq "$(insp e2e-dc-devup '{{.State.Running}}')" true
}
