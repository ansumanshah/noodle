import Link from 'next/link';
import { GithubButton } from '@/components/landing/Hero';
import { ProductIcon } from '@/components/landing/ProductIcon';
import { DownloadButton } from '@/components/site/DownloadButton';
import { Command } from '@/components/ui/Command';
import { Reveal } from '@/components/ui/Reveal';
import type { ComparePage } from '@/lib/compare-pages';
import { siteConfig } from '@/lib/site';

interface ComparePageViewProps {
  page: ComparePage;
}

const link = 'font-medium text-[var(--accent-ink)] hover:underline';

// Search landing page: promise, proof points, steps to switch, when the other tool wins, FAQ, CTA.
export function ComparePageView({ page: c }: ComparePageViewProps) {
  const jsonLd = [
    {
      '@context': 'https://schema.org',
      '@type': 'SoftwareApplication',
      name: 'Noodle',
      description: c.description,
      url: new URL(`/${c.slug}/`, siteConfig.origin).href,
      applicationCategory: 'DeveloperApplication',
      operatingSystem: 'macOS 26 or later, Apple silicon',
      license: 'https://www.apache.org/licenses/LICENSE-2.0',
      offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
      downloadUrl: siteConfig.release.url,
      softwareVersion: siteConfig.release.version,
      sameAs: [`https://github.com/${siteConfig.repo}`],
      author: { '@type': 'Person', name: siteConfig.author },
    },
    {
      '@context': 'https://schema.org',
      '@type': 'FAQPage',
      mainEntity: c.faq.map((f) => ({ '@type': 'Question', name: f.q, acceptedAnswer: { '@type': 'Answer', text: f.a } })),
    },
  ];

  return (
    <div className={`tone-${c.product}`}>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd).replace(/</g, '\\u003c') }} />
      <div className="wash py-14 md:py-20">
        <header className="shell text-center">
          <p className="inline-flex items-center gap-2 text-sm font-semibold text-[var(--p-ink)]">
            <span className="flex size-7 items-center justify-center rounded-full bg-[var(--p)] text-[var(--paper)]">
              <ProductIcon id={c.product} size={15} />
            </span>
            {c.eyebrow}
          </p>
          <h1 className="display mx-auto mt-5 max-w-[18ch] text-balance text-[clamp(2.4rem,6vw,4.2rem)]">{c.h1}</h1>
          <p className="mx-auto mt-5 max-w-[56ch] text-[1.08rem] leading-relaxed text-muted">{c.lede}</p>
          <div className="mt-8 flex flex-wrap items-center justify-center gap-3">
            <DownloadButton />
            <GithubButton />
          </div>
        </header>
      </div>

      <section aria-labelledby="why-title" className="shell mt-16 md:mt-24">
        <h2 id="why-title" className="sr-only">Why Noodle</h2>
        <ul className="grid grid-cols-[minmax(0,1fr)] gap-4 md:grid-cols-2">
          {c.points.map((p, i) => (
            <Reveal key={p.title} delay={i * 0.04}>
              <li className="h-full min-w-0 rounded-card border border-line bg-raised p-6">
                <h3 className="text-lg font-semibold">{p.title}</h3>
                <p className="mt-2 text-[0.95rem] text-muted">{p.text}</p>
              </li>
            </Reveal>
          ))}
        </ul>
        <p className="mt-5 text-sm text-muted">
          <Link href="/docs/benchmarks/" className={link}>
            How I measured it, with the losses <span aria-hidden="true">→</span>
          </Link>
        </p>
      </section>

      <section aria-labelledby="steps-title" className="shell mt-20 max-w-3xl md:mt-28">
        <h2 id="steps-title" className="display text-[clamp(1.8rem,4vw,2.6rem)]">Get started</h2>
        <ol className="mt-6 grid gap-6">
          {c.steps.map((s, i) => (
            <li key={s.text} className="grid grid-cols-[2rem_minmax(0,1fr)] gap-3">
              <span aria-hidden="true" className="display flex size-8 items-center justify-center rounded-full bg-[var(--p)] text-sm text-[var(--paper)]">
                {i + 1}
              </span>
              <div className="min-w-0">
                <p className="pt-1">{s.text}</p>
                {s.code ? <Command command={s.code} className="mt-3" /> : null}
              </div>
            </li>
          ))}
        </ol>
      </section>

      <section aria-labelledby="stay-title" className="shell mt-20 max-w-3xl md:mt-28">
        <h2 id="stay-title" className="display text-[clamp(1.8rem,4vw,2.6rem)]">{c.stay.title}</h2>
        <ul className="mt-6 grid gap-2.5 text-muted">
          {c.stay.items.map((t) => (
            <li key={t} className="flex gap-2.5">
              <span aria-hidden="true" className="mt-[0.55em] size-2 shrink-0 rounded-full bg-[var(--line-strong)]" />
              {t}
            </li>
          ))}
        </ul>
      </section>

      <section aria-labelledby="faq-title" className="shell mt-20 max-w-3xl md:mt-28">
        <h2 id="faq-title" className="display text-[clamp(1.8rem,4vw,2.6rem)]">Questions</h2>
        <div className="mt-6 divide-y divide-[var(--line)] border-y border-line">
          {c.faq.map((f) => (
            <details key={f.q} className="faq group py-4">
              <summary className="flex cursor-pointer list-none items-center justify-between gap-4 font-medium">
                {f.q}
                <span aria-hidden="true" className="faq-plus text-xl text-faint">+</span>
              </summary>
              <p className="faq-body mt-2 text-muted">{f.a}</p>
            </details>
          ))}
        </div>
      </section>

      <section className="shell mt-20 mb-4 text-center md:mt-28">
        <Reveal className="panel-tint rounded-card px-6 py-14 md:py-20">
          <h2 className="display mx-auto max-w-[18ch] text-[clamp(2rem,4.6vw,3.2rem)]">Try Noodle on your Mac.</h2>
          <p className="mx-auto mt-4 max-w-[48ch] text-muted">Free and open source. Apple silicon, macOS 26 or later.</p>
          <div className="mt-8 flex flex-wrap items-center justify-center gap-3">
            <DownloadButton />
            <Link href={`/${c.product}/`} className="spring press hover-lift inline-flex items-center gap-2 h-control rounded-panel border px-4 text-sm font-medium" style={{ borderColor: 'var(--line-strong)' }}>
              Everything it does
            </Link>
          </div>
        </Reveal>
      </section>
    </div>
  );
}
