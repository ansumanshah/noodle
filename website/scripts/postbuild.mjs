// Runs after `next build`. Static export lands in out/.
//   1. Adds a hash-based <meta> Content-Security-Policy to every HTML page (see _headers).
//   2. Copies _headers and _redirects for Cloudflare Pages.
//   3. Writes <page>.md next to each docs page so /docs/<page>.md also serves plain Markdown.
import { createHash } from 'node:crypto';
import { cp, readdir, readFile, writeFile, mkdir } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '..');
const out = path.join(root, 'out');

const files = (await readdir(out, { recursive: true })).filter((f) => f.endsWith('.html'));
let hashes = 0;
const maxHashes = new Map();

for (const file of files) {
  const full = path.join(out, file);
  let html = await readFile(full, 'utf8');
  // Check rendered navigation, including the keyboard shortcut past the header.
  const ids = new Set(Array.from(html.matchAll(/\sid="([^"]+)"/g), (match) => match[1]));
  for (const [, fragment] of html.matchAll(/<a\b[^>]*\shref="#([^"]+)"/g)) {
    if (!ids.has(decodeURIComponent(fragment))) throw new Error(`${file}: no target for #${fragment}`);
  }
  const found = new Set();
  for (const [, attrs, body] of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)) {
    if (/\bsrc=/.test(attrs) || !body) continue;
    if (/type="application\/(ld\+)?json"/.test(attrs)) continue;
    found.add(`'sha256-${createHash('sha256').update(body).digest('base64')}'`);
  }
  hashes += found.size;
  maxHashes.set(file, found.size);
  const policy = `script-src 'self' https://static.cloudflareinsights.com ${[...found].sort().join(' ')}`.trim();
  const meta = `<meta http-equiv="Content-Security-Policy" content="${policy}"/>`;
  // The meta tag must precede every script it governs.
  html = html.replace(/<head>/, `<head>${meta}`);
  await writeFile(full, html);
}

await cp(path.join(root, '_headers'), path.join(out, '_headers'));
await cp(path.join(root, '_redirects'), path.join(out, '_redirects'));

// Agent Skills Discovery index (v0.2.0) from the plugin's skills: SKILL.md alone, or a tar.gz when it has resources.
const skillsSrc = path.join(root, '..', '.claude-plugin', 'skills');
const skillsOut = path.join(out, '.well-known', 'agent-skills');
const sha = (buf) => `sha256:${createHash('sha256').update(buf).digest('hex')}`;
const skills = [];
for (const name of (await readdir(skillsSrc)).sort()) {
  const dir = path.join(skillsSrc, name);
  const md = await readFile(path.join(dir, 'SKILL.md'), 'utf8');
  const description = md.match(/^description:\s*(.+)$/m)?.[1].trim() ?? '';
  const files = await readdir(dir, { recursive: true, withFileTypes: true });
  await mkdir(path.join(skillsOut, name), { recursive: true });
  if (files.filter((f) => f.isFile()).length === 1) {
    await writeFile(path.join(skillsOut, name, 'SKILL.md'), md);
    skills.push({ name, type: 'skill-md', description, url: `/.well-known/agent-skills/${name}/SKILL.md`, digest: sha(md) });
  } else {
    const archive = path.join(skillsOut, `${name}.tar.gz`);
    execFileSync('tar', ['-czf', archive, '-C', skillsSrc, name]);
    skills.push({ name, type: 'archive', description, url: `/.well-known/agent-skills/${name}.tar.gz`, digest: sha(await readFile(archive)) });
  }
}
await writeFile(
  path.join(skillsOut, 'index.json'),
  JSON.stringify({ $schema: 'https://schemas.agentskills.io/discovery/0.2.0/schema.json', skills }, null, 2),
);

// Plain Markdown twins of the docs pages, from the MDX sources minus frontmatter.
const docsDir = path.join(root, 'content/docs');
let twins = 0;
for (const rel of (await readdir(docsDir, { recursive: true })).filter((f) => f.endsWith('.mdx'))) {
  const slug = rel
    .replace(/\.mdx$/, '')
    .split(path.sep)
    .filter((s) => !/^\(.*\)$/.test(s))
    .join('/');
  const target = slug.endsWith('index') ? slug.slice(0, -'index'.length).replace(/\/$/, '') || 'index' : slug;
  const source = await readFile(path.join(docsDir, rel), 'utf8');
  const [, front, body] = source.match(/^---\n([\s\S]*?)\n---\n([\s\S]*)$/);
  const title = front.match(/^title:\s*"?(.*?)"?\s*$/m)?.[1] ?? target;
  const dest = path.join(out, 'docs', `${target}.md`);
  await mkdir(path.dirname(dest), { recursive: true });
  await writeFile(dest, `# ${title}\n${body}`);
  twins += 1;
}

console.log(`postbuild: ${files.length} pages, ${hashes} inline script hashes, ${twins} markdown twins`);
