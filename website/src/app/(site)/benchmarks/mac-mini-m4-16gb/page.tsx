import type { Metadata } from 'next';
import Link from 'next/link';
import { ModelMeasurements } from '@/components/product/ModelMeasurements';
import { SQLiteMeasurement } from '@/components/product/SQLiteMeasurement';
import { siteConfig } from '@/lib/site';

const path = '/benchmarks/mac-mini-m4-16gb/';
const title = 'Mac mini M4 16 GB benchmarks for local models and SQLite';
const description = 'Compare llama.cpp and mlx-serve on short Python repairs, inspect peak memory and download 30 SQLite query timings from a 16 GB Mac mini M4.';

export const metadata: Metadata = {
  title, description, alternates: { canonical: path },
  openGraph: { title, description, url: path, images: ['/media/models-dark.webp'] },
  twitter: { card: 'summary_large_image', title, description, images: ['/media/models-dark.webp'] },
};

const datasets = [
  ['models', 'Short coding repairs on a 16 GB Mac mini M4', 'Six Python expression repairs per configuration, up to 128 tokens per attempt with one retry. Includes median decode speed, process footprint and accuracy.', 'm4-coding'],
  ['sqlite', 'SQLite aggregate query on a 16 GB Mac mini M4', 'Thirty timed read-only queries on 100,000 synthetic orders after five warm-ups in a debug build of Noodle.', 'm4-sqlite'],
].map(([id, name, summary, file]) => ({
  '@type': 'Dataset', name, description: summary, url: new URL(path + '#' + id, siteConfig.origin).href,
  creator: { '@type': 'Person', name: siteConfig.author },
  distribution: { '@type': 'DataDownload', encodingFormat: 'application/json', contentUrl: new URL('/data/' + file + '.json', siteConfig.origin).href },
}));

export default function Page() {
  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify({ '@context': 'https://schema.org', '@graph': datasets }).replace(/</g, '\\u003c') }} />
      <header className="shell pt-16 md:pt-24">
        <p className="eyebrow">Noodle benchmarks · December 2026</p>
        <h1 className="display mt-4 max-w-[19ch] text-balance text-[clamp(2.5rem,6vw,4.6rem)]">Mac mini M4 benchmarks with 16 GB of memory</h1>
        <p className="mt-5 max-w-2xl text-lg leading-relaxed text-muted">Two workloads on the same base Mac mini running macOS 27.3.1. Each measures a different part of the app.</p>
        <nav aria-label="Benchmarks" className="mt-6 flex flex-wrap gap-6 font-medium">
          <a href="#models" className="text-[var(--models-ink)] hover:underline">Local models ↓</a>
          <a href="#sqlite" className="text-[var(--data-ink)] hover:underline">SQLite ↓</a>
        </nav>
      </header>
      <ModelMeasurements details />
      <section aria-labelledby="method" className="shell mt-10">
        <h3 className="text-xl font-semibold" id="method">What the coding scores measure</h3>
        <div className="mt-3 max-w-3xl space-y-3 leading-relaxed text-muted">
          <p>Each run used one local server and six short expression repairs. The grader checked hidden examples and allowed one retry with feedback. Solved includes retries. Invalid formats and truncated answers can fail even if the reasoning looks right.</p>
          <p>Speed is the median over attempts of eight or more tokens. llama.cpp reports predicted tokens per second. For mlx-serve, the test divides completion tokens after the first by the change in the server’s decode timer. Request time excludes server startup. Cache formats, templates and timing methods differ, so these runs cannot establish which engine is faster in general.</p>
          <p>Each model name links to the tested weights. The engine links identify the builds. The JSON includes file sizes and system swap growth. Rerun the short suite using <a className="underline" href={'https://github.com/' + siteConfig.repo + '/blob/main/bench/models-README.md#mac-mini-measurements'}>the benchmark guide</a>.</p>
        </div>
      </section>
      <SQLiteMeasurement details />
      <section className="shell mt-10 mb-20" aria-labelledby="reproduce">
        <h3 className="text-xl font-semibold" id="reproduce">Repeat the SQLite test</h3>
        <p className="mt-3 max-w-3xl leading-relaxed text-muted">From a Noodle source checkout on Mac, run the opt-in test below. It creates and removes a temporary database and prints each sample in milliseconds. Background load can affect timings.</p>
        <pre className="mt-4 overflow-x-auto rounded-panel bg-surface p-5 font-mono text-sm"><code>NOODLE_SQLITE_BENCHMARK=1 swift test --package-path app --filter DatabaseBenchmarkTests</code></pre>
        <Link className="mt-6 inline-block font-medium hover:underline" href="/benchmarks/resources/">See container benchmarks →</Link>
      </section>
    </>
  );
}
