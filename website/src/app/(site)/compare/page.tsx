import type { Metadata } from 'next';
import Link from 'next/link';
import { comparePages } from '@/lib/compare-pages';
import { PageSchema } from '@/components/site/PageSchema';

export const metadata: Metadata = {
  title: 'Compare',
  description: 'How Noodle compares with other ways to run containers, models and CI on a Mac, and when the other tool is the better pick.',
  alternates: { canonical: '/compare/' },
};

export default function Page() {
  return (
    <>
      <PageSchema path="/compare/" name="Compare" type="CollectionPage" description={metadata.description!} items={comparePages.map((p) => ({ name: p.title, path: `/${p.slug}/` }))} />
      <div className="wash py-14 md:py-20">
        <header className="shell text-center">
          <h1 className="display mx-auto max-w-[18ch] text-balance text-[clamp(2.4rem,6vw,4.2rem)]">Compare</h1>
          <p className="mx-auto mt-5 max-w-[48ch] text-[1.08rem] leading-relaxed text-muted">
            Each page says what Noodle does better, and when the other tool is the better pick.
          </p>
        </header>
      </div>
      <ul className="shell mt-8 grid max-w-4xl grid-cols-[minmax(0,1fr)] gap-4 md:grid-cols-2">
        {comparePages.map((p) => (
          <li key={p.slug} className={`tone-${p.product} min-w-0`}>
            <Link href={`/${p.slug}/`} className="spring hover-lift block h-full rounded-card border border-line bg-raised p-5">
              <span className="font-semibold text-[var(--p-ink)]">
                {p.eyebrow} <span aria-hidden="true">→</span>
              </span>
              <span className="mt-1.5 block text-sm text-muted">{p.description}</span>
            </Link>
          </li>
        ))}
      </ul>
    </>
  );
}
