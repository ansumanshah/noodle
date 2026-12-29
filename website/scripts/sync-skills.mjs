#!/usr/bin/env node
/**
 * Sync skill metadata from:
 *   1. Noodle plugin skills:  ../.claude-plugin/skills/<slug>/SKILL.md
 *   2. ansumanshah/skills:    ../../skills/skills/<slug>/SKILL.md (+ skills.sh.json)
 *
 * Strictly read-only on both source repos. Writes src/generated/skills.json so
 * Next.js static builds work even when ../../skills is not checked out.
 *
 *   node scripts/sync-skills.mjs
 */
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';

const websiteDir = path.resolve(import.meta.dirname, '..');
const noodleSkillsDir = path.resolve(websiteDir, '..', '.claude-plugin', 'skills');
const sharedSkillsRoot = path.resolve(websiteDir, '..', '..', 'skills');
const outPath = path.join(websiteDir, 'src', 'generated', 'skills.json');

if (process.env.NOODLE_WEBSITE_RELEASE === '1') {
  // A release uses the reviewed snapshot, independent of a sibling checkout or GitHub main.
  const snapshot = JSON.parse(readFileSync(outPath, 'utf8'));
  if (!Array.isArray(snapshot.groups) || !Array.isArray(snapshot.skills)) {
    throw new Error('Release requires a committed skill snapshot.');
  }
  process.exit(0);
}

const cleanText = (s) =>
  s
    .replace(/```[\s\S]*?```/g, '')
    .replace(/`([^`]+)`/g, '$1')
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/\*\*([^*]+)\*\*/g, '$1')
    .replace(/\*([^*]+)\*/g, '$1')
    .replace(/[—–]/g, '-')
    .replace(/\s+/g, ' ')
    .trim();

const truncate = (s, max) => {
  const c = cleanText(s);
  if (c.length <= max) return c;
  const slice = c.slice(0, max - 1);
  const space = slice.lastIndexOf(' ');
  const base = space > max * 0.6 ? slice.slice(0, space) : slice;
  return `${base.replace(/[\s,;:.|/-]+$/, '')}...`;
};

const SHARED_RAW_BASE = 'https://raw.githubusercontent.com/ansumanshah/skills/main';

const ACRONYMS = new Set(['pr', 'ui', 'qa', 'cli', 'tdd', 'seo', 'mcp', 'ai', 'api']);

const humanize = (slug) =>
  slug
    .split('-')
    .map((w) => (ACRONYMS.has(w) ? w.toUpperCase() : w.charAt(0).toUpperCase() + w.slice(1)))
    .join(' ');

function parseSkillMarkdown(raw, label) {
  const fmMatch = raw.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/);
  if (!fmMatch) throw new Error(`Missing YAML frontmatter in ${label}`);
  const [, fm, body] = fmMatch;

  const name = fm.match(/^name:\s*(.+)$/m)?.[1]?.trim().replace(/^["']|["']$/g, '') ?? '';
  let description = '';
  const descLine = fm.match(/^description:\s*(.*)$/m);
  if (descLine) {
    const val = descLine[1].trim();
    if (val === '|' || val === '>') {
      const rest = fm.slice(descLine.index + descLine[0].length).split(/\r?\n/);
      const collected = [];
      for (const line of rest) {
        if (!line.trim()) continue;
        if (/^[a-zA-Z_-]+:/.test(line)) break;
        collected.push(line.trim());
      }
      description = collected.join(' ');
    } else {
      description = val.replace(/^["']|["']$/g, '');
    }
  }
  if (!name || !description) throw new Error(`Missing name/description in ${label}`);

  const lines = body.split(/\r?\n/);
  const h1 = cleanText(lines.find((l) => /^#\s+/.test(l))?.replace(/^#\s+/, '') ?? humanize(name));
  const sections = lines
    .filter((l) => /^##\s+/.test(l))
    .map((l) => cleanText(l.replace(/^##\s+/, '')))
    .filter(Boolean)
    .slice(0, 8);

  const paras = [];
  let current = [];
  let inCode = false;
  for (const line of lines) {
    if (line.trim().startsWith('```')) {
      inCode = !inCode;
      continue;
    }
    if (inCode) continue;
    if (/^#/.test(line) || /^[-*]\s/.test(line) || /^\d+\.\s/.test(line) || /^\|/.test(line)) {
      if (current.length) {
        paras.push(cleanText(current.join(' ')));
        current = [];
      }
      continue;
    }
    if (!line.trim()) {
      if (current.length) {
        paras.push(cleanText(current.join(' ')));
        current = [];
      }
      continue;
    }
    current.push(line.trim());
  }
  if (current.length) paras.push(cleanText(current.join(' ')));
  const summary = paras.filter((p) => p.length > 25).slice(0, 2);

  return {
    name,
    heading: h1,
    description: cleanText(description),
    summary,
    sections,
  };
}

const parseSkill = (mdPath) => parseSkillMarkdown(readFileSync(mdPath, 'utf8'), mdPath);

const formatSharedSeoTitle = (heading, slug) => {
  const lowerHeading = heading.toLowerCase();
  if (lowerHeading === slug.toLowerCase() || lowerHeading === humanize(slug).toLowerCase()) {
    return truncate(`${humanize(slug)}: Agent Skill`, 51);
  }
  if (heading.length <= 36) {
    return truncate(`${heading} (${slug})`, 51);
  }
  return truncate(`${humanize(slug)}: Agent Skill`, 51);
};

async function fetchText(url) {
  const res = await fetch(url, { signal: AbortSignal.timeout(8000) });
  if (!res.ok) throw new Error(`HTTP ${res.status} for ${url}`);
  return res.text();
}

const NOODLE_TONE = {
  noodle: 'models',
  'noodle-models': 'models',
  'noodle-containers': 'containers',
  'noodle-runners': 'runners',
  'optimize-dockerfile': 'containers',
};

const groups = [];
const skills = [];

// 1. Noodle plugin skills (from this repo)
if (existsSync(noodleSkillsDir)) {
  const slugs = readdirSync(noodleSkillsDir)
    .filter((d) => existsSync(path.join(noodleSkillsDir, d, 'SKILL.md')))
    .sort((a, b) => (a === 'noodle' ? -1 : b === 'noodle' ? 1 : a.localeCompare(b)));

  groups.push({
    id: 'noodle',
    title: 'Noodle on Mac',
    description: 'Drive local models, Docker containers, Linux VMs, GitHub Actions runners and Dockerfile builds from your coding agent.',
    tone: 'models',
    slugs,
  });

  for (const slug of slugs) {
    const parsed = parseSkill(path.join(noodleSkillsDir, slug, 'SKILL.md'));
    const seoTitle = truncate(`${parsed.heading}: Agent Skill`, 51);
    skills.push({
      slug,
      name: parsed.name,
      heading: parsed.heading,
      group: 'noodle',
      groupTitle: 'Noodle on Mac',
      tone: NOODLE_TONE[slug] ?? 'models',
      requiresNoodle: slug !== 'optimize-dockerfile',
      sourceRepo: 'ansumanshah/noodle',
      sourcePath: `.claude-plugin/skills/${slug}/SKILL.md`,
      githubUrl: `https://github.com/ansumanshah/noodle/blob/main/.claude-plugin/skills/${slug}/SKILL.md`,
      description: parsed.description,
      seoTitle,
      seoDescription: truncate(parsed.description, 155),
      summary: parsed.summary,
      sections: parsed.sections,
      install: [
        { label: 'Install Noodle (Homebrew)', cmd: 'brew install --cask ansumanshah/tap/noodle' },
        { label: 'Add with skills CLI', cmd: `npx skills add ansumanshah/noodle --skill ${slug}` },
      ],
    });
  }
}

// 2. General coding-agent skills (from ansumanshah/skills, read-only)
const sharedSkillsDir = path.join(sharedSkillsRoot, 'skills');
const sharedConfigPath = path.join(sharedSkillsRoot, 'skills.sh.json');
const groupTone = {
  'Running agents': 'runners',
  'Shipping PRs': 'containers',
  'Think and write': 'models',
};

const buildSharedSkillEntry = (slug, groupTitle, parsed) => ({
  slug,
  name: parsed.name,
  heading: parsed.heading,
  group: groupTitle.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
  groupTitle,
  tone: groupTone[groupTitle] ?? 'models',
  requiresNoodle: false,
  sourceRepo: 'ansumanshah/skills',
  sourcePath: `skills/${slug}/SKILL.md`,
  githubUrl: `https://github.com/ansumanshah/skills/blob/main/skills/${slug}/SKILL.md`,
  description: parsed.description,
  seoTitle: formatSharedSeoTitle(parsed.heading, slug),
  seoDescription: truncate(parsed.description, 155),
  summary: parsed.summary,
  sections: parsed.sections,
  install: [
    { label: 'All agents (skills CLI)', cmd: `npx skills add ansumanshah/skills --skill ${slug}` },
    { label: 'Claude Code marketplace', cmd: 'claude plugin marketplace add ansumanshah/skills' },
    { label: 'Gemini CLI extension', cmd: 'gemini extensions install https://github.com/ansumanshah/skills' },
  ],
});

let previous = null;
if (existsSync(outPath)) {
  try {
    previous = JSON.parse(readFileSync(outPath, 'utf8'));
  } catch {
    previous = null;
  }
}

if (existsSync(sharedSkillsDir) && existsSync(sharedConfigPath)) {
  // Tier 1: Local checkout (read-only)
  const cfg = JSON.parse(readFileSync(sharedConfigPath, 'utf8'));
  for (const g of cfg.groupings ?? []) {
    const valid = [];
    for (const slug of g.skills ?? []) {
      const mdPath = path.join(sharedSkillsDir, slug, 'SKILL.md');
      if (!existsSync(mdPath)) continue;
      valid.push(slug);
      skills.push(buildSharedSkillEntry(slug, g.title, parseSkill(mdPath)));
    }
    if (valid.length) {
      groups.push({
        id: g.title.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
        title: g.title,
        description: g.description,
        tone: groupTone[g.title] ?? 'models',
        slugs: valid,
      });
    }
  }
} else {
  // Tier 2: GitHub raw fallback
  try {
    const cfg = JSON.parse(await fetchText(`${SHARED_RAW_BASE}/skills.sh.json`));
    const allSlugs = [...new Set((cfg.groupings ?? []).flatMap((g) => g.skills ?? []))];
    const fetchedEntries = await Promise.all(
      allSlugs.map(async (slug) => {
        const url = `${SHARED_RAW_BASE}/skills/${slug}/SKILL.md`;
        const raw = await fetchText(url);
        return [slug, parseSkillMarkdown(raw, url)];
      }),
    );
    const parsedBySlug = new Map(fetchedEntries);
    for (const g of cfg.groupings ?? []) {
      const valid = [];
      for (const slug of g.skills ?? []) {
        const parsed = parsedBySlug.get(slug);
        if (!parsed) continue;
        valid.push(slug);
        skills.push(buildSharedSkillEntry(slug, g.title, parsed));
      }
      if (valid.length) {
        groups.push({
          id: g.title.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
          title: g.title,
          description: g.description,
          tone: groupTone[g.title] ?? 'models',
          slugs: valid,
        });
      }
    }
    console.log(`Fetched ${parsedBySlug.size} shared skills from GitHub raw fallback.`);
  } catch (err) {
    // Tier 3: Offline fallback — preserve existing ansumanshah/skills entries
    if (previous?.skills && previous?.groups) {
      const sharedSkills = previous.skills.filter((s) => s.sourceRepo === 'ansumanshah/skills');
      const sharedGroupIds = new Set(sharedSkills.map((s) => s.group));
      const sharedGroups = previous.groups.filter((g) => sharedGroupIds.has(g.id));
      skills.push(...sharedSkills);
      groups.push(...sharedGroups);
      console.warn(
        `Warning: could not fetch ansumanshah/skills (${err.message}); preserved ${sharedSkills.length} existing skills from ${outPath}.`,
      );
    } else {
      console.warn(`Warning: could not fetch ansumanshah/skills (${err.message}) and no existing ${outPath} found.`);
    }
  }
}

// Sanity check: unique slugs
const seen = new Set();
for (const s of skills) {
  if (seen.has(s.slug)) throw new Error(`Duplicate skill slug: ${s.slug}`);
  seen.add(s.slug);
}

const nextPayload = { groups, skills };
const unchanged =
  previous &&
  JSON.stringify({ groups: previous.groups, skills: previous.skills }) === JSON.stringify(nextPayload);
const updated = unchanged && previous.updated ? previous.updated : new Date().toISOString().slice(0, 10);

mkdirSync(path.dirname(outPath), { recursive: true });
writeFileSync(outPath, JSON.stringify({ updated, ...nextPayload }, null, 2) + '\n');
console.log(`Wrote ${skills.length} skills across ${groups.length} groups to ${outPath}`);
