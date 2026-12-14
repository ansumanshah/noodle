# Noodle agent sandbox image. Built locally by `noodle agent build`.
# Holds no secrets and no user code. Claude Code is installed from npm at build time and is not part
# of the Noodle source tree (Anthropic's commercial terms, not Apache-2.0).
FROM node:22-bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates ripgrep bash curl \
 && rm -rf /var/lib/apt/lists/*
# uid 1000 belongs to the base image's `node` user; replace it with `agent`.
RUN userdel -r node && useradd -m -u 1000 -s /bin/bash agent

WORKDIR /opt/noodle-agent
COPY package.json package-lock.json ./
# The npm cache lives in a build cache mount, so a version bump in package.json re-downloads only what changed.
RUN --mount=type=cache,target=/root/.npm npm ci --omit=dev --no-audit --no-fund
COPY proxy.mjs run-claude.sh sandbox-note.md ./

ENV NODE_ENV=production \
    PATH=/opt/noodle-agent/node_modules/.bin:$PATH \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    DISABLE_TELEMETRY=1 \
    DISABLE_ERROR_REPORTING=1 \
    DISABLE_AUTOUPDATER=1

USER agent
WORKDIR /work
ENTRYPOINT ["/opt/noodle-agent/run-claude.sh"]
