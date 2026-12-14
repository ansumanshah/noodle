# 0034. One Compose stack per git worktree

Status: accepted, implemented in 26.12.8 (2026-12-13)

## Problem
Coding agents work in parallel git worktrees and run the same compose file. The stacks collide on the project name (two worktrees with the same folder name, or a `name:` in the file), and with it on container names and volumes, and on published host ports. The compose file must not change.

## Decision
Two opt-ins, both made by `noodle stacks isolate`, then plain `docker compose` works.

1. **Project name**: `COMPOSE_PROJECT_NAME=<repo>-<worktree>` in the `.env` beside the compose file. Compose reads it itself and it beats a `name:` in the file. git keeps worktree names unique within a repository. A tracked `.env` is never written; the command prints the `export` line instead.
2. **Ports** (`--remap-ports`): `git config noodle.ports auto`, stored in the repository's shared `.git/config`, so it covers every worktree and is never committed. When the engine cannot bind a published port ("port is already allocated") for a container whose `com.docker.compose.project.working_dir` is in such a repository, it binds a free one.

Nothing else is stored. Worktree, branch and repository are read from the working_dir label and git's files.

## What Docker clients expect from port bindings
`HostConfig.PortBindings` is what was asked; `NetworkSettings.Ports` and the list's `Ports` are what is bound. `docker compose port`, `docker ps` and Testcontainers read the latter, the same as for a random port. So the remap needs no API change, does not change Compose's config hash, and the next start tries the asked port again. The list adds `RequestedPort` only on a moved port; Docker clients ignore unknown fields.

A pinned port never moves without the repository's opt-in. Without it, and for containers that are not from Compose, behaviour is Docker's.

## Commands
- `noodle stacks`: every Compose stack with branch, worktree, folder and URLs.
- `noodle stacks down [project|path] [--volumes]`: `docker compose down` for this worktree's stacks, found by label, so it also works after the folder is deleted (`down <path>`). In the main checkout, `down` also removes the stacks of deleted worktrees that sat inside it: their folders are gone, so they match by path prefix. A live nested worktree is left alone.
- The app's Compose page groups a repository's worktree stacks and shows branch and moved ports.

## Rejected
- **The engine derives the project name.** Compose computes names on the client and then asks for them by label, so the engine would have to rewrite names and filters on every call. That changes the API for everyone.
- **`noodle compose` wrapper with a generated override file.** Every command would have to go through the wrapper; one plain `docker compose up` would put the clashing ports back.
- **A daemon-wide remap setting.** It would move ports for people who do not use worktrees.

## Limits
- `container_name`, and volumes or networks with a fixed `name:` or `external: true`, stay shared. Docker reports the container name conflict.
- A moved port can differ between starts. Services inside a stack talk by service name and are unaffected; a URL baked into config is not.
- `isolate` is per worktree (`.env` is not copied by git); the port opt-in is once per repository.
