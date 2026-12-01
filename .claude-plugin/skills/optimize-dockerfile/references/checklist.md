# Dockerfile checklist

Biggest payoff first. Apply what fits, skip what doesn't, and note why in the report.

## 1. Send less build context

A missing `.dockerignore` sends `.git`, `node_modules`, build output and local env files to the builder. Every `COPY . .` then misses the cache whenever any of them changes.

```gitignore
.git
node_modules
dist
build
target
.venv
__pycache__
*.log
.env
.env.*
Dockerfile*
.dockerignore
```

Keep anything the build reads. Check that `docker build` still finds its files.

## 2. Copy dependency manifests before source

The layer that installs dependencies should depend only on the lockfile, so an ordinary source edit reuses it.

```dockerfile
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
```

The same shape works for `requirements.txt`, `uv.lock`, `go.mod`/`go.sum`, `Cargo.toml`/`Cargo.lock` and `pom.xml`.

## 3. Keep cache-busting values late

A layer misses the cache when its instruction, its inputs or any earlier layer changes. So anything that changes on every build belongs at the end:

- `ARG GIT_SHA`, `ARG BUILD_DATE` and the `LABEL` or `ENV` that use them go after the install and build steps. Every `RUN` after an `ARG` sees it as an environment variable and misses the cache when its value changes, so declare it after the last `RUN` that doesn't need it. An `ARG` before `FROM` must be declared again inside the stage to be used there.
- Copy only what a step needs. `COPY src/ src/` before `RUN make` beats `COPY . .`, which also pulls in docs, tests and CI config.
- Keep `apt-get update` in the same `RUN` as its `install`, so a cached update never pairs with a new package list.
- Split slow, rarely changing steps (system packages, toolchains) from fast, frequent ones (app build) into separate, earlier layers.
- A version bump in `package.json` or `pyproject.toml` also invalidates the install layer. That's expected; don't strip the version to avoid it.
- Monorepos: copy every workspace's manifest before installing, or use `pnpm fetch` or `turbo prune --docker`, so one package's source edit doesn't reinstall everything.
- `RUN --mount=type=bind,target=.` builds from source without copying it into a layer, when only the output needs to ship.
- Independent stages build in parallel. A test stage can sit beside the runtime stage and be built with `--target test`.

## 4. Carry the cache into CI

A fresh CI runner starts cold every time unless the cache travels with it:

```sh
docker buildx build --cache-from type=registry,ref=ghcr.io/org/app:cache \
  --cache-to type=registry,ref=ghcr.io/org/app:cache,mode=max -t app .
```

On GitHub Actions, `type=gha` stores it in the Actions cache instead. `mode=max` keeps the build stages too, not just the final image.

## 5. Build in one stage, run in another

Compilers, headers, dev dependencies and caches stay in the build stage. The final stage copies only the artifact.

```dockerfile
FROM golang:1.25 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /out/app ./cmd/app

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/app /app
ENTRYPOINT ["/app"]
```

Pick the runtime base by what the program needs at run time:

| Needs | Base |
| --- | --- |
| A static binary only | `scratch` or `distroless/static` |
| glibc, no shell | `distroless/base` or `distroless/cc` |
| A language runtime | the official `-slim` image |
| A shell or an entrypoint script | `-slim` or Alpine |

Alpine uses musl. Native Python wheels and some Node addons rebuild from source or behave differently on musl. Prefer `-slim` unless the project already runs on Alpine.

## 6. Cache package downloads across builds

BuildKit cache mounts keep the package manager's download cache out of the image and reuse it across builds, including cold ones on the same builder.

```dockerfile
RUN --mount=type=cache,target=/root/.npm npm ci
RUN --mount=type=cache,target=/root/.cache/pip pip install -r requirements.txt
RUN --mount=type=cache,target=/root/.cache/uv uv sync --frozen --no-dev
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build go build ./...
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends ca-certificates
```

For the apt mount, a Debian base also needs `rm -f /etc/apt/apt.conf.d/docker-clean` earlier in the stage, or the cache stays empty. Add `# syntax=docker/dockerfile:1` as the first line if the builder is older than BuildKit 0.12.

## 7. Install less, and clean up in the same layer

- apt: `--no-install-recommends`, and `rm -rf /var/lib/apt/lists/*` in the same `RUN` when you don't use a cache mount.
- apk: `apk add --no-cache`.
- pip: `--no-cache-dir`, only when there's no cache mount; with one, it defeats the mount.
- npm: `npm ci --omit=dev` for the runtime stage.

A file deleted in a later layer still ships in the earlier one. Clean up in the same `RUN` that made the mess.

## 8. Run as a non-root user

```dockerfile
RUN useradd --system --uid 10001 app        # Debian, Ubuntu
RUN adduser -S -D -H -u 10001 app           # Alpine
USER app
```

Use `COPY --chown=app:app` rather than `RUN chown -R`, which copies the whole tree into a new layer.

Distroless `:nonroot` tags already have one. Check that the app doesn't write to a root-owned path, that it doesn't bind a port below 1024, and that existing volumes aren't owned by root. Ask before changing the user of an image others already run.

## 9. Make it repeatable

- Pin the base image to a version tag, and to a digest when the project wants reproducible builds: `FROM node:22.21-slim@sha256:...`.
- Use the lockfile install (`npm ci`, `uv sync --frozen`, `pip install --require-hashes`, `cargo build --locked`).
- Use exec-form `CMD ["node", "server.js"]`, so signals reach the process. Node and Python as PID 1 still ignore SIGTERM unless they handle it, so add `docker run --init` or `tini` when `docker stop` waits 10 seconds. Keep shell form when the command relies on `$VAR` expansion.

## 10. Smaller wins

- `COPY --link` lets a `COPY` layer be reused on top of a changed base. `RUN` steps after it still rebuild.
- `ADD` only for local tar archives. Use `curl` with a checksum, or `ADD --checksum=`, for downloads.
- Multi-arch: build with `--platform` and use `TARGETARCH` in download URLs, instead of hardcoding `amd64`.
- Merging every `RUN` into one rarely helps size once cleanup sits in the right layer, and it hurts caching. Merge only steps that create and delete the same files.
