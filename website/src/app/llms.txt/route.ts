import { docsLlms } from '@/lib/source';
import { siteConfig } from '@/lib/site';

export const revalidate = false;

// llms.txt format: H1, a one-line summary, key facts, then the generated docs index.
const intro = `# Noodle

> ${siteConfig.description} Apache-2.0, Apple silicon, macOS 26 or later.

- Install: \`brew install --cask ansumanshah/tap/noodle\`, or the DMG from ${siteConfig.release.notes} (version ${siteConfig.release.version}, macOS 26 or later)
- Source: https://github.com/${siteConfig.repo}
- Models: MLX and GGUF behind an OpenAI and Anthropic compatible endpoint on localhost (\`noodle model run qwen3.5-4b\`, \`noodle model endpoint\`)
- Containers: the \`docker\` CLI, Compose and Buildx work unchanged against Noodle's Docker Engine API
- Databases: read-only SQL and table browsing without AI. Optional questions can send the question, schema information and sample values to Anthropic. See /docs/models/data/ before sharing.
- Runners: change \`runs-on\` and GitHub Actions jobs run on this Mac in throwaway Linux containers, or on macOS when opted in
- Agent skills: /skills/ (SKILL.md workflows for Claude Code, Codex, Gemini CLI, Cursor and Noodle) · /.well-known/agent-skills/index.json · Full docs as one file: /llms-full.txt

`;

export async function GET() {
  const docs = await (await docsLlms.serve('/llms.txt'))!.text();
  return new Response(intro + docs.replace(/^# .*\n+/, '## Docs\n\n'), {
    headers: { 'Content-Type': 'text/plain; charset=utf-8' },
  });
}
