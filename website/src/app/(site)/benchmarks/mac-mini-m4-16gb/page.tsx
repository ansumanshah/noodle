import type { Metadata } from 'next';
import Link from 'next/link';
import { ModelMeasurements, ShortRepairs } from '@/components/product/ModelMeasurements';
import { repairs } from '@/lib/bugfix';
import { SQLiteMeasurement } from '@/components/product/SQLiteMeasurement';
import { siteConfig } from '@/lib/site';
import { PageSchema } from '@/components/site/PageSchema';

const path = '/benchmarks/mac-mini-m4-16gb/';
const title = 'Mac mini M4 16 GB benchmarks for local models and SQLite';
const description = repairs.length
  ? 'Compare Dory 2.0 4B, OpenFrogNano 4B, Qwen 4, Inkling 2 Mini and Gemma 4 on six Python fixes with 2,048 tokens per attempt on a 16 GB Mac mini M4.'
  : 'Short coding repairs by local models and a timed SQLite query on a 16 GB Mac mini M4, with the method for a longer Python bug-fix test.';

export const metadata: Metadata = {
  title, description, alternates: { canonical: path },
  openGraph: { title, description, url: path, images: ['/media/models-dark.webp'] },
  twitter: { card: 'summary_large_image', title, description, images: ['/media/models-dark.webp'] },
};

const datasets = [
  ...(repairs.length ? [['models', 'Python bug fixes on a 16 GB Mac mini M4', 'Six Python functions, six tests each and 2,048 tokens per attempt. Includes outcomes, first-pass accuracy, speed and peak process footprint.', 'm4-bugfix']] : []),
  ['short-repairs', 'Short coding repairs on a 16 GB Mac mini M4', 'Six Python expression repairs per configuration, up to 128 tokens per attempt with one retry. Includes median decode speed, process footprint and accuracy.', 'm4-coding'],
  ['sqlite', 'SQLite aggregate query on a 16 GB Mac mini M4', 'Thirty timed read-only queries on 100,000 synthetic orders after five warm-ups in a debug build of Noodle.', 'm4-sqlite'],
].map(([id, name, summary, file]) => ({
  '@type': 'Dataset', name, description: summary, url: new URL(path + '#' + id, siteConfig.origin).href,
  creator: { '@type': 'Person', name: siteConfig.author },
  license: 'https://www.apache.org/licenses/LICENSE-2.0',
  distribution: { '@type': 'DataDownload', encodingFormat: 'application/json', contentUrl: new URL('/data/' + file + '.json', siteConfig.origin).href },
}));

export default function Page() {
  return (
    <>
      <PageSchema path={path} name={title} description={description} parents={[{ name: 'Benchmarks', path: '/benchmarks/resources/' }]} extra={{ mainEntity: datasets }} />
      <header className="shell pt-16 md:pt-24">
        <p className="eyebrow">Noodle benchmarks · Apple silicon</p>
        <h1 className="display mt-4 max-w-[19ch] text-balance text-[clamp(2.5rem,6vw,4.6rem)]">Mac mini M4 benchmarks with 16 GB of memory</h1>
        <p className="mt-5 max-w-2xl text-lg leading-relaxed text-muted">Check which models pass unit tests, inspect earlier speed measurements and see how long a local SQLite query took.</p>
        <nav aria-label="Benchmarks" className="mt-6 flex flex-wrap gap-6 font-medium">
          <a href="#models" className="text-[var(--models-ink)] hover:underline">Local models ↓</a>
          <a href="#sqlite" className="text-[var(--data-ink)] hover:underline">SQLite ↓</a>
        </nav>
      </header>
      <ModelMeasurements details />
      <section aria-labelledby="method" className="shell mt-10">
        <h3 className="text-xl font-semibold" id="method">How we test each fix</h3>
        <div className="mt-3 max-w-3xl space-y-3 leading-relaxed text-muted">
          <p>The tasks cover invoice tax, interrupted downloads, capped charges, missing samples, model memory estimates and expiring requests. Each prompt includes a failing function and one test. The grader checks five more cases and allows one retry with feedback.</p>
          <p>We request thinking, a 4,096-token context and up to 2,048 tokens per answer including reasoning. A fix must pass all six checks. Interrupted runs have no score. Only full results replayed through the grader appear here.</p>
          <p>Dory 2.0 uses <a className="underline" href="https://github.com/shan18/llama.cpp/tree/c7a2009584dce855eb7dece379010e89f1ceb521">a separate llama.cpp build</a> with two loops and an F16 cache. OpenFrogNano uses llama.cpp b13494 with a Q8 cache. Both use Q4_K_M weights.</p>
          <p>In the results file, 1 means a first-attempt pass, 2 means a pass on retry and 0 means unresolved. <a className="underline" href={'https://github.com/' + siteConfig.repo + '/blob/main/bench/models-README.md#unit-tested-bug-fixes'}>Reproduce the coding test</a>.</p>
        </div>
      </section>
      <ShortRepairs />
      <section aria-labelledby="short-method" className="shell mt-6">
        <h3 className="text-xl font-semibold" id="short-method">How the earlier speed test differs</h3>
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
