---
name: optimize-dockerfile
description: Make a Dockerfile build faster and its image smaller and safer, measured before and after. Use when asked to optimize, slim or review a Dockerfile, improve layer caching, or when an image is too big or a small code change forces a slow rebuild.
---

# Optimize a Dockerfile

Works with any engine the `docker` CLI talks to: Docker Desktop, OrbStack, Colima, Podman's Docker socket or Noodle. Every claim in the final report comes from a measurement, not from the checklist.

## 1. Measure the baseline

Keep the original as `Dockerfile.before`, then run the `measure.sh` that sits in this skill's `scripts/` folder from the project root:

```sh
cp Dockerfile Dockerfile.before
<skill>/scripts/measure.sh -f Dockerfile.before -t app:before --edit src/main.py .
```

Point `--edit` at a source file people change often. The script builds three times: cold (no layer cache, empty cache mounts, fresh base pull), cached with nothing changed, and after a one-line edit to that file, which it then restores. It prints one JSON line: image size, layer count, the three build times, user and base image. Save it. When the task is about caching, the edit rebuild is the number that matters. A source file the build doesn't copy will show no change: pick one it does.

Then find the command that proves the image still works, for example its test command, a `curl` against its port, or `docker run --rm app:before --version`. Prefer one the project already uses (CI, Compose healthcheck, README).

Done when you have the baseline JSON and a proof command that passes against `app:before`.

## 2. Find where the bytes and seconds go

```sh
docker history --no-trunc --format '{{.Size}}\t{{.CreatedBy}}' app:before | head -20
```

Read the Dockerfile, the `.dockerignore` (often missing) and the files the build copies. Name the language and package manager.

Done when you can name the three largest layers and the step that invalidates the cache on an ordinary source edit.

## 3. Change the Dockerfile

Work through [checklist.md](references/checklist.md) in its order, which runs from biggest payoff to smallest. For the language's stage layout, use its section in [recipes.md](references/recipes.md).

Keep the image's contract identical unless the user agrees to a change:
- entrypoint and command, including shell form: converting `CMD npm start` to exec form stops `$VAR` expansion
- exposed ports, environment variables, working directory, `VOLUME` and `STOPSIGNAL`
- the user and UID: existing volumes may be owned by root, so moving to a non-root user needs the user's agreement
- tools a healthcheck calls (`curl`, `wget`, a shell). Distroless and scratch remove them, which breaks a Compose or Dockerfile `HEALTHCHECK`.
- the platforms the image is built for
- paths other images or volumes rely on

Leave application code alone. Keep secrets out of layers: use `RUN --mount=type=secret`, never `ARG`, `ENV` or `COPY` of a key.

Done when the new Dockerfile builds.

## 4. Verify

```sh
<skill>/scripts/measure.sh -f Dockerfile -t app:after --edit src/main.py .
```

Use the same `--edit` file as the baseline.

Run the proof command against `app:after`.

If the proof fails, the image is red. Find the change that broke it, usually a missing runtime library, a shell the entrypoint needs, or a file the slim stage forgot to copy. Fix or revert that change, then measure again.

Done when the proof passes against `app:after` and both JSON lines are in hand.

## 5. Report

Give a before and after table: size, layers, cold build, cached build, edit rebuild, user. Show the change for each row. Under it:
- each change, with one line on why it helped
- anything you left out on purpose, with the reason. For example: "kept a Debian base, because the entrypoint script needs bash".
- the two `measure.sh` commands, which still work because `Dockerfile.before` is kept

Cached build times under about a second are mostly noise. Say so rather than claiming a win.

Done when every number in the report came from `measure.sh` output in this session.
