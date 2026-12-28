import type { Metadata } from 'next';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { Command } from '@/components/ui/Command';
import { siteConfig } from '@/lib/site';
import { allSkills, getSkill, skillsInGroup, skillsUpdated } from '@/lib/skills';

export function generateStaticParams() {
  return allSkills.map((s) => ({ slug: s.slug }));
}

export async function generateMetadata({
  params,
}: {
  params: Promise<{ slug: string }>;
}): Promise<Metadata> {
  const { slug } = await params;
  const skill = getSkill(slug);
  if (!skill) return {};
  return {
    title: skill.seoTitle,
    description: skill.seoDescription,
    alternates: { canonical: `/skills/${skill.slug}/` },
  };
}

export default async function SkillDetailPage({
  params,
}: {
  params: Promise<{ slug: string }>;
}) {
  const { slug } = await params;
  const skill = getSkill(slug);
  if (!skill) notFound();

  const siblings = skillsInGroup(skill.group).filter((s) => s.slug !== skill.slug);
  const canonicalUrl = `${siteConfig.origin}/skills/${skill.slug}/`;

  const jsonLd = [
    {
      '@context': 'https://schema.org',
      '@type': 'BreadcrumbList',
      itemListElement: [
        { '@type': 'ListItem', position: 1, name: 'Home', item: `${siteConfig.origin}/` },
        { '@type': 'ListItem', position: 2, name: 'Skills', item: `${siteConfig.origin}/skills/` },
        { '@type': 'ListItem', position: 3, name: skill.heading, item: canonicalUrl },
      ],
    },
    {
      '@context': 'https://schema.org',
      '@type': 'TechArticle',
      headline: skill.heading,
      description: skill.seoDescription,
      url: canonicalUrl,
      dateModified: skillsUpdated,
      inLanguage: 'en',
      isAccessibleForFree: true,
      author: { '@type': 'Person', name: siteConfig.author },
      publisher: { '@type': 'Organization', name: siteConfig.name, url: siteConfig.origin },
    },
  ];

  return (
    <>
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd).replace(/</g, '\\u003c') }}
      />
      <article className={`tone-${skill.tone}`}>
        <div className="wash py-12 md:py-16">
          <div className="shell max-w-3xl">
            <nav aria-label="Breadcrumb" className="text-xs text-faint">
              <Link href="/" className="hover:text-ink">Home</Link>
              <span className="mx-1.5">/</span>
              <Link href="/skills/" className="hover:text-ink">Skills</Link>
              <span className="mx-1.5">/</span>
              <span className="text-muted">{skill.slug}</span>
            </nav>

            <p className="eyebrow mt-5 text-[var(--p-ink)]">
              {skill.groupTitle} ·{' '}
              {skill.requiresNoodle ? 'Noodle on Mac' : 'Works without Noodle'}
            </p>
            <h1 className="display mt-2 text-balance text-[clamp(2rem,5vw,3.2rem)]">
              {skill.heading}
            </h1>
            <p className="mt-4 max-w-[60ch] text-[1.06rem] leading-relaxed text-muted">
              {skill.description}
            </p>
            <p className="mt-3 text-xs text-faint">
              Works in Claude Code, Codex, Gemini CLI, Cursor and any agent that reads{' '}
              <code className="font-mono">SKILL.md</code> files.
            </p>
          </div>
        </div>

        <div className="shell max-w-3xl py-10 space-y-10">
          <section aria-labelledby="install-heading">
            <h2 id="install-heading" className="text-lg font-semibold tracking-tight">
              Install
            </h2>
            <div className="mt-3 grid gap-3">
              {skill.install.map((item) => (
                <div key={item.cmd}>
                  <p className="mb-1 text-xs text-faint">{item.label}</p>
                  <Command command={item.cmd} />
                </div>
              ))}
            </div>
            <div className="mt-4 flex flex-wrap gap-3">
              <a
                href={skill.githubUrl}
                rel="noopener"
                className="inline-flex items-center rounded-panel border border-line bg-raised px-3.5 py-2 text-sm font-medium hover:text-[var(--p-ink)]"
              >
                Read SKILL.md on GitHub →
              </a>
              <Link
                href="/skills/"
                className="inline-flex items-center rounded-panel border border-line px-3.5 py-2 text-sm text-muted hover:text-ink"
              >
                ← All skills
              </Link>
            </div>
          </section>

          {skill.summary.length > 0 && (
            <section aria-labelledby="overview-heading">
              <h2 id="overview-heading" className="text-lg font-semibold tracking-tight">
                What it does
              </h2>
              <div className="mt-3 space-y-3 text-sm leading-relaxed text-muted">
                {skill.summary.map((para, i) => (
                  <p key={i}>{para}</p>
                ))}
              </div>
            </section>
          )}

          {skill.sections.length > 0 && (
            <section aria-labelledby="sections-heading">
              <h2 id="sections-heading" className="text-lg font-semibold tracking-tight">
                Inside this SKILL.md
              </h2>
              <ol className="mt-3 grid gap-2 sm:grid-cols-2">
                {skill.sections.map((sec, i) => (
                  <li
                    key={sec}
                    className="rounded-panel border border-line bg-raised px-3.5 py-2.5 text-sm text-muted"
                  >
                    <span className="mr-2 font-mono text-xs text-faint">{String(i + 1).padStart(2, '0')}</span>
                    {sec}
                  </li>
                ))}
              </ol>
            </section>
          )}

          {siblings.length > 0 && (
            <section aria-labelledby="related-heading" className="border-t border-line pt-8">
              <h2 id="related-heading" className="eyebrow mb-4">
                More in {skill.groupTitle}
              </h2>
              <ul className="grid gap-3 sm:grid-cols-2">
                {siblings.map((sib) => (
                  <li key={sib.slug}>
                    <Link
                      href={`/skills/${sib.slug}/`}
                      className="spring hover-lift block rounded-card border border-line bg-raised p-4"
                    >
                      <span className="font-mono text-xs text-[var(--p-ink)]">{sib.slug}</span>
                      <span className="mt-1 block text-sm font-medium text-ink">
                        {sib.heading} →
                      </span>
                    </Link>
                  </li>
                ))}
              </ul>
            </section>
          )}
        </div>
      </article>
    </>
  );
}
