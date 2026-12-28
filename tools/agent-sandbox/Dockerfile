# Noodle agent sandbox images, one per agent on a shared base. Built locally by `noodle agent build`.
# They hold no secrets and no user code. The agents are installed from npm at build time and are not part of the Noodle
# source tree (Claude Code: Anthropic's commercial terms; Codex: Apache-2.0).
FROM node:22-bookworm-slim AS base

RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates ripgrep bash curl \
 && rm -rf /var/lib/apt/lists/*
# uid 1000 belongs to the base image's `node` user; replace it with `agent`.
RUN userdel -r node && useradd -m -u 1000 -s /bin/bash agent

WORKDIR /opt/noodle-agent
ENV NODE_ENV=production PATH=/opt/noodle-agent/node_modules/.bin:$PATH

# `noodle agent build --codex` stops here.
FROM base AS codex
COPY codex/package.json codex/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --omit=dev --no-audit --no-fund
COPY proxy.mjs openai.mjs sandbox-note.md codex/codex.toml codex/run-codex.sh ./
USER agent
WORKDIR /work
ENTRYPOINT ["/opt/noodle-agent/run-codex.sh"]

FROM base AS claude
COPY package.json package-lock.json ./
# The npm cache lives in a build cache mount, so a version bump in package.json re-downloads only what changed.
RUN --mount=type=cache,target=/root/.npm npm ci --omit=dev --no-audit --no-fund
COPY proxy.mjs openai.mjs sandbox-note.md run-claude.sh ./
ENV CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    DISABLE_TELEMETRY=1 \
    DISABLE_ERROR_REPORTING=1 \
    DISABLE_AUTOUPDATER=1
USER agent
WORKDIR /work
ENTRYPOINT ["/opt/noodle-agent/run-claude.sh"]
