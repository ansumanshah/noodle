import { docsLlms } from '@/lib/source';
import { repairs } from '@/lib/bugfix';
import { siteConfig } from '@/lib/site';

export const revalidate = false;

// llms.txt format: H1, a one-line summary, key facts, then the generated docs index.
const intro = `# Noodle

> ${siteConfig.description} Apache-2.0, Apple silicon, macOS 26 or later.

- Install: \`brew install --cask ansumanshah/tap/noodle\`, or the DMG from ${siteConfig.release.notes} (version ${siteConfig.release.version}, macOS 26 or later)
- Try a Compose project without moving anything: \`noodle setup --no-use\`, then \`noodle try\` in its folder. It compares a copy with the current Docker engine and removes the copy. It asks first: a service that sends mail or calls other systems does so in the copy too, so pass \`--yes\` only after the user agrees
- Source: https://github.com/${siteConfig.repo}
- Models: MLX and GGUF behind an OpenAI and Anthropic compatible endpoint on localhost (\`noodle model run qwen3.5-4b\`, \`noodle model endpoint\`)
- Containers: the \`docker\` CLI, Compose and Buildx work against Noodle's Docker Engine API. [Options that differ](${siteConfig.origin}/docs/containers/migrating.md)
- Databases: SQL and table browsing work without AI. With On this Mac, Apple Intelligence proposes a calculation locally. The connected database executes the approved query. Claude can receive the question, schema details and samples.
- Runners: change \`runs-on\` and GitHub Actions jobs run on this Mac in throwaway Linux containers, or on macOS when opted in
- MCP server: \`noodle mcp install --client claude-code|codex|cursor\`. Web page and approved-folder tools; \`--containers\` and \`--databases\` add more. [Guide](${siteConfig.origin}/docs/models/mcp.md)
- Agent skills: /skills/ (SKILL.md workflows for Claude Code, Codex, Gemini CLI, Cursor and Noodle) · /.well-known/agent-skills/index.json · Full docs as one file: /llms-full.txt

## Models, databases and measurements

- [Compare local models](${siteConfig.origin}/docs/models/compare.md) · For You, Compare and Auto Optimize in the Library.
- [Memory fit estimates](${siteConfig.origin}/models/fit/) · Estimates do not establish coding quality.
- [Database guide](${siteConfig.origin}/docs/models/data.md) · Connections, SQL, privacy, CSV export and Apple Intelligence.
- [Mac mini M4, 16 GB](${siteConfig.origin}/benchmarks/mac-mini-m4-16gb/) · Methods and limitations.
- [Coding selection test](${siteConfig.origin}/benchmarks/mac-mini-m4-16gb/#models) · Dory 2.0 4B, OpenFrogNano 4B, Qwen 4, Inkling 2 Mini and Gemma 4. Six functions, 2,048 tokens per attempt. ${repairs.length ? '[Verified runs](' + siteConfig.origin + '/data/m4-bugfix.json)' : 'No complete runs published yet.'}
- [Earlier short repair results](${siteConfig.origin}/data/m4-coding.json) · 128-token attempts. Excluded from Coding recommendations.
- [SQLite timings](${siteConfig.origin}/data/m4-sqlite.json) · Local sample orders, no AI or network.

`;

export async function GET() {
  const docs = await (await docsLlms.serve('/llms.txt'))!.text();
  return new Response(intro + docs.replace(/^# .*\n+/, '## Docs\n\n'), {
    headers: { 'Content-Type': 'text/plain; charset=utf-8' },
  });
}
