import { siteConfig } from '@/lib/site';
import Link from 'next/link';
import type { Metadata } from 'next';
import { Bars } from '@/components/ui/Bars';
import { EngineCharts } from '@/components/bench/EngineCharts';
import fresh from '../../../../../public/data/fresh-boot-resources.json';
import run from '../../../../../public/data/engines.json';
import { PageSchema } from '@/components/site/PageSchema';

export const metadata: Metadata = {
  title: 'Container benchmarks',
  description: 'Same-Mac measurements of container startup, host CPU and physical memory against OrbStack, Kiri and others.',
  alternates: { canonical: '/benchmarks/resources/' },
};

const freshEngines = new Set(['noodle', 'orbstack']);
const startupMetrics = [
  { id: 'cli.run', label: 'Docker CLI' },
  { id: 'api.lifecycle.bridge', label: 'Bridge API' },
  { id: 'api.lifecycle.none', label: 'No-network API' },
] as const;

export default function ResourceBenchmarks() {
  if ([...fresh.rows, ...fresh.passes].some(({ engine }) => !freshEngines.has(engine))) {
    throw new Error('Unexpected engine in public fresh-boot samples');
  }
  const timed = fresh.method.freshBootsPerEngine * fresh.method.startupSamplesPerBoot;
  const hl = (engine: string) => engine === 'noodle';

  return (
    <div className="shell py-14 md:py-20">
      <PageSchema
        path="/benchmarks/resources/"
        name="Container benchmarks"
        description={metadata.description!}
        extra={{
          mainEntity: {
            '@type': 'Dataset',
            name: 'Ten containers on one Mac mini M4: memory, CPU and warm start',
            description: 'Host memory, host CPU and warm start times for Noodle and OrbStack, three Linux boots per engine.',
            creator: { '@type': 'Person', name: siteConfig.author },
            license: 'https://www.apache.org/licenses/LICENSE-2.0',
            distribution: { '@type': 'DataDownload', encodingFormat: 'application/json', contentUrl: 'https://getnoodle.dev/data/fresh-boot-resources.json' },
          },
        }}
      />
      <header className="max-w-2xl">
        <p className="eyebrow">Performance</p>
        <h1 className="display mt-4 text-[clamp(2.2rem,5vw,3.4rem)]">Container benchmarks</h1>
        <p className="mt-4 text-muted">
          Noodle against other Mac container engines on one Mac: how much they use with ten containers running, and how long a warm start takes. M4 Mac mini, {fresh.method.vCPUs} vCPUs and {fresh.method.vmMemoryMiB / 1024} GiB per VM, image <code>{fresh.method.image}</code>.
        </p>
        <nav aria-label="On this page" className="mt-5 flex gap-5 text-sm font-medium text-[var(--accent-ink)]">
          <a href="#resources" className="hover:underline">CPU and memory</a>
          <a href="#startup" className="hover:underline">Startup</a>
          <a href="#engines" className="hover:underline">Every engine</a>
        </nav>
      </header>

      <section id="resources" className="mt-14 scroll-mt-24">
        <h2 className="text-2xl font-semibold tracking-tight">Ten containers running</h2>
        <p className="mt-2 max-w-2xl text-sm text-muted">Median across {fresh.method.freshBootsPerEngine} fresh VM boots. CPU is a percentage of one host core. Physical memory includes the engine and its VM helper. The Mac was busy with other work during these boots (load average 7.5 to 14.6).</p>
        <div className="mt-5 grid gap-4 md:grid-cols-2">
          <Bars label="Host CPU" unit="%" decimals={2} rows={fresh.rows.map((r) => ({ name: r.name, value: r.hostCPUPercent, highlight: hl(r.engine) }))} />
          <Bars label="Host physical memory" unit="MB" decimals={0} rows={fresh.rows.map((r) => ({ name: r.name, value: r.hostMemoryMB, highlight: hl(r.engine) }))} />
        </div>
      </section>

      <section id="startup" className="mt-14 scroll-mt-24">
        <h2 className="text-2xl font-semibold tracking-tight">Warm container startup</h2>
        <p className="mt-2 max-w-2xl text-sm text-muted">Bars show p50, with p95 beside each value. The CLI runs <code>docker run --rm alpine:3.20 true</code>. The API times create, start, wait and remove.</p>
        <div className="mt-5 grid gap-4 md:grid-cols-3">
          {startupMetrics.map(({ id, label }) => (
            <Bars
              key={id}
              label={label}
              unit="ms"
              decimals={2}
              rows={fresh.rows.map((r) => ({ name: r.name, value: r.startup[id].p50Ms, note: `p95 ${r.startup[id].p95Ms.toFixed(1)}`, highlight: hl(r.engine) }))}
            />
          ))}
        </div>
        <p className="mt-4 text-sm text-muted">
          Each boot used {fresh.method.startupWarmups} warmups and {fresh.method.startupSamplesPerBoot} timed runs. p50 is the median of the boot medians. p95 pools all {timed} timings.{' '}
          <a href="/data/fresh-boot-resources.json" className="font-medium text-[var(--accent-ink)] hover:underline">Raw fresh-boot samples</a>{' · '}
          <Link href="/docs/benchmarks/" className="font-medium text-[var(--accent-ink)] hover:underline">Methodology</Link>
        </p>
      </section>

      <section id="engines" className="mt-14 scroll-mt-24">
        <h2 className="text-2xl font-semibold tracking-tight">Same Mac, every engine</h2>
        <p className="mt-2 max-w-2xl text-sm text-muted">
          {run.settings.cpus} vCPUs and {run.settings.memory_mib} MiB each, {run.passes} alternating passes, one engine up at a time. <Link href="/docs/benchmarks/#engines" className="font-medium text-[var(--accent-ink)] hover:underline">Full table and method</Link>
        </p>
        <EngineCharts />
      </section>
    </div>
  );
}
