import Link from 'next/link';
import type { Metadata } from 'next';
import { Bars } from '@/components/ui/Bars';
import { EngineCharts } from '@/components/bench/EngineCharts';
import fresh from '../../../../../public/data/fresh-boot-resources.json';
import matrix from '../../../../../public/data/resources-10-matrix.json';
import startup from '../../../../../public/data/orbstack-startup.json';
import run from '../../../../../public/data/engines.json';

export const metadata: Metadata = {
  title: 'Container benchmarks',
  description: 'Same-Mac measurements of container startup, host CPU and physical memory against OrbStack, Kiri and others.',
  alternates: { canonical: '/benchmarks/resources/' },
};

const freshEngines = new Set(['noodle', 'orbstack']);
const engines = [
  { engine: 'noodle', name: 'Noodle' },
  { engine: 'orbstack', name: 'OrbStack' },
  { engine: 'colima', name: 'Colima' },
  { engine: 'docker-desktop', name: 'Docker Desktop' },
  { engine: 'podman', name: 'Podman' },
];
const startupMetrics = [
  { id: 'cli.run', label: 'Docker CLI' },
  { id: 'api.lifecycle.bridge', label: 'Bridge API' },
  { id: 'api.lifecycle.none', label: 'No-network API' },
] as const;

const median = (values: number[]) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];

export default function ResourceBenchmarks() {
  if ([...fresh.rows, ...fresh.passes].some(({ engine }) => !freshEngines.has(engine))) {
    throw new Error('Unexpected engine in public fresh-boot samples');
  }
  const older = engines.map(({ engine, name }) => {
    const passes = matrix.results.filter((p) => p.engine === engine);
    if (passes.length !== matrix.passesPerEngine) throw new Error(`Incomplete benchmark: ${engine}`);
    return { engine, name, cpu: median(passes.map((p) => p.cpuPercent)), memory: median(passes.map((p) => p.memoryMB)) };
  });
  const timed = fresh.method.freshBootsPerEngine * fresh.method.startupSamplesPerBoot;
  const hl = (engine: string) => engine === 'noodle';

  return (
    <div className="shell py-14 md:py-20">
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
          <a href="#earlier" className="hover:underline">Earlier runs</a>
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

      <details id="earlier" className="mt-14 scroll-mt-24 rounded-card border border-line bg-surface">
        <summary className="cursor-pointer p-5 font-semibold">
          Earlier runs <span className="ml-2 text-sm font-normal text-muted">Five-engine footprint and earlier startup timings</span>
        </summary>
        <div className="grid gap-5 p-5 pt-0">
          <p className="text-sm text-muted">Medians of three matched passes. CPU is the share of one host core over {matrix.cpuWindowSeconds} seconds. OrbStack&apos;s measurements came from one VM session. Docker Desktop&apos;s first pass followed onboarding.</p>
          <div className="grid gap-4 md:grid-cols-2">
            <Bars label="Host CPU" unit="%" decimals={2} rows={older.map((r) => ({ name: r.name, value: r.cpu, highlight: hl(r.engine) }))} />
            <Bars label="Host physical memory" unit="MB" decimals={0} rows={older.map((r) => ({ name: r.name, value: r.memory, highlight: hl(r.engine) }))} />
          </div>
          <div className="grid gap-4 md:grid-cols-3">
            {startupMetrics.map(({ id, label }) => (
              <Bars
                key={id}
                label={`${label}, earlier run`}
                unit="ms"
                decimals={2}
                rows={engines.flatMap(({ engine, name }) => {
                  const s = startup.results.find((row) => row.engine === engine && row.metric === id);
                  return s ? [{ name, value: s.p50Ms, note: `p95 ${s.p95Ms.toFixed(1)}`, highlight: hl(engine) }] : [];
                })}
              />
            ))}
          </div>
          <p className="text-sm">
            <a href="/data/resources-10-matrix.json" className="font-medium text-[var(--accent-ink)] hover:underline">Raw footprint passes</a>{' · '}
            <a href="/data/orbstack-startup.json" className="font-medium text-[var(--accent-ink)] hover:underline">Raw startup samples</a>
          </p>
        </div>
      </details>
    </div>
  );
}
