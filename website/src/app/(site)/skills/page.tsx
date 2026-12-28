import type { Metadata } from 'next';
import Link from 'next/link';
import { Command } from '@/components/ui/Command';
import { siteConfig } from '@/lib/site';
import { allSkills, skillGroups, skillsInGroup } from '@/lib/skills';

export const metadata: Metadata = {
  title: 'Agent Skills for Claude Code, Codex & Mac',
  description:
    `${allSkills.length} open-source SKILL.md workflows for Claude Code, Codex, Gemini CLI, Cursor and Noodle: multi-agent worktrees, PR shipping, Docker and local models.`,
  alternates: { canonical: '/skills/' },
};

const jsonLd = [
  {
    '@context': 'https://schema.org',
    '@type': 'CollectionPage',
    name: 'Agent Skills for Claude Code, Codex & Mac',
    description: metadata.description,
    url: `${siteConfig.origin}/skills/`,
    mainEntity: {
      '@type': 'ItemList',
      numberOfItems: allSkills.length,
      itemListElement: allSkills.map((s, i) => ({
        '@type': 'ListItem',
        position: i + 1,
        name: s.heading,
        url: `${siteConfig.origin}/skills/${s.slug}/`,
      })),
    },
  },
  {
    '@context': 'https://schema.org',
    '@type': 'BreadcrumbList',
    itemListElement: [
      { '@type': 'ListItem', position: 1, name: 'Home', item: `${siteConfig.origin}/` },
      { '@type': 'ListItem', position: 2, name: 'Skills', item: `${siteConfig.origin}/skills/` },
    ],
  },
];

export default function SkillsPage() {
  return (
    <>
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd).replace(/</g, '\\u003c') }}
      />
      <div className="wash py-14 md:py-20">
        <header className="shell text-center">
          <p className="eyebrow">{allSkills.length} SKILL.md files · Claude Code · Codex · Gemini CLI · Cursor</p>
          <h1 className="display mx-auto mt-3 max-w-[18ch] text-balance text-[clamp(2.4rem,6vw,4.2rem)]">
            Agent skills
          </h1>
          <p className="mx-auto mt-5 max-w-[54ch] text-[1.08rem] leading-relaxed text-muted">
            Short Markdown files that teach coding agents how to run parallel worktrees, check real apps, ship PRs and drive Noodle on your Mac. The workflow skills work without Noodle.
          </p>
        </header>

        <section className="shell mt-10 max-w-3xl" aria-labelledby="install-skills-heading">
          <h2 id="install-skills-heading" className="eyebrow mb-3 text-center">
            Install the workflow pack
          </h2>
          <div className="grid gap-2.5">
            <Command command="npx skills add ansumanshah/skills -g" />
            <Command command="claude plugin marketplace add ansumanshah/skills" />
            <Command command="gemini extensions install https://github.com/ansumanshah/skills" />
          </div>
          <p className="mt-3 text-center text-xs text-faint">
            Source:{' '}
            <a href="https://github.com/ansumanshah/skills" rel="noopener" className="underline hover:text-ink">
              ansumanshah/skills
            </a>{' '}
            and{' '}
            <a href="https://github.com/ansumanshah/noodle" rel="noopener" className="underline hover:text-ink">
              ansumanshah/noodle
            </a>
            . Read every file before installing.
          </p>
        </section>
      </div>

      <div className="shell mt-8 max-w-5xl space-y-14">
        {skillGroups.map((group) => {
          const items = skillsInGroup(group.id);
          return (
            <section key={group.id} id={group.id} className="scroll-mt-20">
              <div className="flex flex-wrap items-baseline justify-between gap-2 border-b border-line pb-3">
                <div>
                  <h2 className="text-xl font-semibold tracking-tight">{group.title}</h2>
                  <p className="mt-1 text-sm text-muted">{group.description}</p>
                </div>
                <span className="font-mono text-xs text-faint">{items.length} skills</span>
              </div>
              <ul className="mt-5 grid grid-cols-[minmax(0,1fr)] gap-4 md:grid-cols-2 lg:grid-cols-3">
                {items.map((skill) => (
                  <li key={skill.slug} className={`tone-${skill.tone} min-w-0`}>
                    <Link
                      href={`/skills/${skill.slug}/`}
                      className="spring hover-lift flex h-full flex-col justify-between rounded-card border border-line bg-raised p-5"
                    >
                      <span>
                        <span className="flex items-center justify-between gap-2">
                          <span className="font-mono text-xs text-[var(--p-ink)]">{skill.slug}</span>
                          {skill.requiresNoodle ? (
                            <span className="rounded border border-line px-1.5 py-0.5 text-[10px] font-medium uppercase tracking-wide text-faint">
                              Noodle
                            </span>
                          ) : (
                            <span className="text-[10px] font-medium uppercase tracking-wide text-faint">
                              Any agent
                            </span>
                          )}
                        </span>
                        <span className="mt-2 block font-semibold text-ink">
                          {skill.heading} <span aria-hidden="true">→</span>
                        </span>
                        <span className="mt-1.5 block text-sm leading-relaxed text-muted">
                          {skill.seoDescription}
                        </span>
                      </span>
                      <span className="mt-4 block font-mono text-[11px] text-faint">
                        {skill.sourceRepo}
                      </span>
                    </Link>
                  </li>
                ))}
              </ul>
            </section>
          );
        })}
      </div>
    </>
  );
}
