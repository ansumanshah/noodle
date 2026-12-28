# E2E sandbox image: the real proxy and entry point from tools/agent-sandbox, a scripted fake `claude` instead of
# Claude Code (no npm download, no API), and a fake model API. Built by tests/e2e/agent.sh.
FROM node:22-bookworm-slim
WORKDIR /opt/noodle-agent
COPY proxy.mjs openai.mjs run-claude.sh sandbox-note.md ./
COPY fake-claude.mjs /usr/local/bin/claude
COPY fake-upstream.mjs /opt/e2e/fake-upstream.mjs
RUN chmod 755 /usr/local/bin/claude /opt/noodle-agent/run-claude.sh
USER node
WORKDIR /work
ENTRYPOINT ["/opt/noodle-agent/run-claude.sh"]
