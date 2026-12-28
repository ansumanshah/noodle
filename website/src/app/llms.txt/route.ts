import { docsLlms } from '@/lib/source';
import { siteConfig } from '@/lib/site';

export const revalidate = false;

// llms.txt format: H1, a one-line summary, key facts, then the generated docs index.
const intro = `# Noodle

> Free, open source (Apache-2.0) Mac app for Apple silicon that runs local AI models, Docker-compatible containers and GitHub Actions runners in one small VM. About 7 MB idle, no account, no telemetry.

- Install: \`brew install --cask ansumanshah/tap/noodle\`, or the DMG from ${siteConfig.release.notes} (version ${siteConfig.release.version}, macOS 26 or later)
- Source: https://github.com/${siteConfig.repo}
- Models: MLX and GGUF behind an OpenAI and Anthropic compatible endpoint on localhost (\`noodle model run qwen3.5-4b\`, \`noodle model endpoint\`)
- Containers: the \`docker\` CLI, Compose and Buildx work unchanged against Noodle's Docker Engine API
- Runners: change \`runs-on\` and GitHub Actions jobs run on this Mac in throwaway Linux containers, or on macOS when opted in
- Agent skills: /skills/ (23 SKILL.md workflows for Claude Code, Codex, Gemini CLI, Cursor and Noodle) · /.well-known/agent-skills/index.json · Full docs as one file: /llms-full.txt

`;

export async function GET() {
  const docs = await (await docsLlms.serve('/llms.txt'))!.text();
  return new Response(intro + docs.replace(/^# .*\n+/, '## Docs\n\n'), {
    headers: { 'Content-Type': 'text/plain; charset=utf-8' },
  });
}
