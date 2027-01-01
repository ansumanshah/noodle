import type { Metadata } from 'next';
import Link from 'next/link';
import { Screenshot } from '@/components/landing/Media';
import { DownloadButton } from '@/components/site/DownloadButton';
import { Faq } from '@/components/site/Faq';
import { Command } from '@/components/ui/Command';
import { Reveal } from '@/components/ui/Reveal';
import { dataFacts, dataFaq, stores } from '@/lib/data-page';
import { shot } from '@/lib/media';
import { ProductDetails } from '@/components/product/ProductDetails';
import { SQLiteMeasurement } from '@/components/product/SQLiteMeasurement';
import { PageSchema } from '@/components/site/PageSchema';

const lede = 'Browse PostgreSQL, MySQL and SQLite on your Mac. Run read-only SQL, export results to CSV or review a calculation suggested by Apple Intelligence.';

export const metadata: Metadata = {
  title: 'Read-only SQL client for Mac: Postgres, MySQL, SQLite',
  description: lede,
  alternates: { canonical: '/data/' },
  openGraph: { url: '/data/' },
};

export default function Page() {
  return (
    <>
      <PageSchema path="/data/" name="Noodle Databases" description={lede} faq={dataFaq} />
      <div className="tone-data wash py-14 md:py-20">
        <header className="shell text-center">
          <p className="eyebrow">Databases</p>
          <h1 className="display mx-auto mt-5 max-w-[16ch] text-balance text-[clamp(2.6rem,6.5vw,4.6rem)]">Explore your database.</h1>
          <p className="mx-auto mt-5 max-w-[54ch] text-[1.08rem] leading-relaxed text-muted">{lede}</p>
          <div className="mt-8 flex flex-wrap justify-center gap-4">
            <DownloadButton />
            <Link href="/docs/models/data/" className="inline-flex h-control items-center rounded-panel border border-line px-4 text-sm font-medium">Connect a database →</Link>
          </div>
          <ProductDetails id="data" />
        </header>
        <Reveal className="shell mt-12 max-w-[1080px]">
          <Screenshot shot={shot('data')} alt="A read-only SQL query grouping sample payments by country, with revenue results and Copy Table and Save CSV controls." priority />
        </Reveal>
      </div>

      <section aria-labelledby="facts-title" className="shell tone-data mt-20 md:mt-28">
        <h2 id="facts-title" className="display max-w-[22ch] text-balance text-[clamp(2rem,4.4vw,3rem)]">Check the answer.</h2>
        <ul className="mt-10 grid grid-cols-[minmax(0,1fr)] gap-4 md:grid-cols-2">
          {dataFacts.map((f) => (
            <li key={f.title} className="min-w-0 rounded-card border border-line bg-raised p-6">
              <h3 className="text-lg font-semibold">{f.title}</h3>
              <p className="mt-2 text-[0.95rem] text-muted">{f.text}</p>
            </li>
          ))}
        </ul>
        <p className="mt-6 text-sm">
          <Link href="/docs/models/data/#what-claude-is-told" className="font-medium text-[var(--p-ink)] hover:underline">What a request to Claude includes <span aria-hidden="true">→</span></Link>
        </p>
      </section>

      <SQLiteMeasurement />

      <section aria-labelledby="stores-title" className="shell tone-containers mt-20 md:mt-28">
        <Reveal className="max-w-2xl">
          <p className="eyebrow">Containers</p>
          <h2 id="stores-title" className="display mt-3 text-balance text-[clamp(2rem,4.4vw,3rem)]">Run the rest of your stack beside it.</h2>
          <p className="mt-4 text-muted">
            Redis, MinIO for S3 files, MySQL and others run from their own images with the <code className="font-mono text-[0.9em]">docker</code> commands you know.
          </p>
        </Reveal>
        <Reveal className="mt-10 max-w-[1080px]">
          <Screenshot shot={shot('stores')} alt="Noodle's Containers page with Postgres, Redis and MinIO running." />
        </Reveal>
        <ul className="mt-10 grid grid-cols-[minmax(0,1fr)] gap-x-8 gap-y-5 sm:grid-cols-2 md:grid-cols-3">
          {stores.map((s) => (
            <li key={s.name}>
              <h3 className="font-semibold">{s.name}</h3>
              <p className="mt-0.5 text-sm text-muted">{s.kind}</p>
              <code className="mt-1 block truncate font-mono text-xs text-faint">{s.image}</code>
            </li>
          ))}
        </ul>
        <Command command="docker --context noodle compose up -d" className="mt-8 w-full max-w-[27rem]" />
        <p className="mt-3 text-sm">
          <Link href="/docs/containers/databases/" className="font-medium text-[var(--p-ink)] hover:underline">A Compose file with Postgres, Redis and MinIO <span aria-hidden="true">→</span></Link>
        </p>
      </section>

      <Faq items={dataFaq} className="mt-20 md:mt-28" />
    </>
  );
}
