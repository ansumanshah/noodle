# Stage layouts by language

Starting points. Keep the project's own versions, paths and commands, and fit these around them.

## Node

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22-slim AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci

FROM deps AS build
COPY . .
RUN npm run build && npm prune --omit=dev

FROM node:22-slim
WORKDIR /app
ENV NODE_ENV=production
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY package.json ./
USER node
CMD ["node", "dist/server.js"]
```

- pnpm: `corepack enable` (Node 24 and earlier) or `npm i -g pnpm@<lockfile's version>` (Node 25+, which ships no corepack). Copy `pnpm-lock.yaml`, and cache `/root/.local/share/pnpm/store`.
- Next.js: set `output: 'standalone'` in `next.config`, then make the runtime stage:

  ```dockerfile
  COPY --from=build /app/.next/standalone ./
  COPY --from=build /app/.next/static ./.next/static
  COPY --from=build /app/public ./public
  ENV HOSTNAME=0.0.0.0
  CMD ["node", "server.js"]
  ```

## Python

```dockerfile
# syntax=docker/dockerfile:1
FROM python:3.13-slim AS build
COPY --from=ghcr.io/astral-sh/uv:0.9 /uv /usr/local/bin/uv
WORKDIR /app
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv uv sync --frozen --no-dev --no-install-project
COPY . .
RUN --mount=type=cache,target=/root/.cache/uv uv sync --frozen --no-dev

FROM python:3.13-slim
WORKDIR /app
COPY --from=build /app /app
ENV PATH="/app/.venv/bin:$PATH"
RUN useradd --system --uid 10001 app
USER app
CMD ["python", "-m", "app"]
```

- With pip: build a venv in the build stage (`python -m venv /venv && /venv/bin/pip install --no-cache-dir -r requirements.txt`) and copy `/venv`.
- Packages that compile C extensions need `build-essential` in the build stage only.

## Go

See the example in [checklist.md](checklist.md#5-build-in-one-stage-run-in-another). Add `-trimpath -ldflags='-s -w'`. With `CGO_ENABLED=0`, `distroless/static` or `scratch` works. `scratch` also needs `ca-certificates` copied in if the app makes HTTPS calls.

## Rust

```dockerfile
# syntax=docker/dockerfile:1
FROM rust:1-slim-bookworm AS build
WORKDIR /src
COPY . .
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/usr/local/cargo/git \
    --mount=type=cache,target=/src/target \
    cargo build --release --locked && cp target/release/app /app

FROM gcr.io/distroless/cc-debian12:nonroot
COPY --from=build /app /app
ENTRYPOINT ["/app"]
```

Keep the build and runtime on the same Debian release (`-bookworm` with `debian12`), or the binary can fail with `GLIBC_2.xx not found`. The `target` cache mount is gone after the `RUN`, so copy the binary out inside the same step. For big workspaces, `cargo-chef` caches dependency builds as their own layer.

## Java

```dockerfile
FROM eclipse-temurin:21-jdk AS build
WORKDIR /src
COPY mvnw pom.xml ./
COPY .mvn .mvn
RUN --mount=type=cache,target=/root/.m2 ./mvnw -q dependency:go-offline
COPY src src
RUN --mount=type=cache,target=/root/.m2 ./mvnw -q package -DskipTests

FROM eclipse-temurin:21-jre
COPY --from=build /src/target/app.jar /app.jar
USER 10001
ENTRYPOINT ["java", "-jar", "/app.jar"]
```

Set `<finalName>app</finalName>` in `pom.xml`: a glob like `target/*.jar` fails when the build also makes sources or shaded jars. A JRE base is roughly half the JDK's size. `jlink` can cut a custom runtime smaller still, at the cost of a longer build.
