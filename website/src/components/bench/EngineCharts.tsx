import { Bars } from '@/components/ui/Bars';
import run from '../../../public/data/engines.json';

type Metric = { unit: string; value: number | null; per_pass: (number | null)[] };
type Engine = { p50_median_of_passes: Record<string, Metric>; footprint_median: Record<string, { daemon_mb?: number; vm_helper_mb?: number }> };

const SOURCE = '/data/engines.json';
const NAMES: Record<string, string> = {
  noodle: 'Noodle',
  kiri: 'Kiri',
  orbstack: 'OrbStack',
  'docker-desktop': 'Docker Desktop',
  'rancher-desktop': 'Rancher Desktop',
  colima: 'Colima',
  podman: 'Podman Desktop',
};
// Noodle first, then whatever else the run recorded.
const engines = Object.entries(run.engines as unknown as Record<string, Engine>).sort(([a], [b]) => Number(b === 'noodle') - Number(a === 'noodle'));
const name = (id: string) => NAMES[id] ?? id;

const charts = [
  { id: 'cli.run', label: 'docker run, bridge', caption: 'Warm start of alpine through the Docker CLI.' },
  { id: 'api.lifecycle.bridge', label: 'API lifecycle, bridge', caption: 'Create, start, wait and remove through the API.' },
  { id: 'cli.parallel', label: 'Parallel starts', caption: 'Containers started per second, many at once.', higher: true },
  { id: 'cli.pull.cold', label: 'Cold pull', caption: 'First pull of an image over the network.' },
] as const;

function metricBars(id: string) {
  return engines.flatMap(([e, v]) => {
    const m = v.p50_median_of_passes[id];
    return m?.value == null ? [] : [{ name: name(e), value: m.value, highlight: e === 'noodle' }];
  });
}

export function EngineCharts() {
  const memory = engines.flatMap(([e, v]) => {
    const f = v.footprint_median['20-containers'];
    return f ? [{ name: name(e), value: (f.daemon_mb ?? 0) + (f.vm_helper_mb ?? 0), highlight: e === 'noodle' }] : [];
  });
  return (
    <div className="not-prose my-6 grid gap-4 md:grid-cols-2">
      {charts.map((c) => (
        <Bars key={c.id} label={c.label} unit={run.engines.noodle.p50_median_of_passes[c.id].unit} decimals={c.id === 'cli.pull.cold' ? 0 : 1} higherIsBetter={'higher' in c} rows={metricBars(c.id)} caption={c.caption} source={SOURCE} />
      ))}
      <Bars label="Memory, 20 containers running" unit="MB" decimals={0} rows={memory} caption="Host daemon plus its VM helper." source={SOURCE} />
    </div>
  );
}
