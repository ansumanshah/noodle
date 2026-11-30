import { Bars, ChartFoot } from '@/components/ui/Bars';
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

// One line per engine through its three per-pass p50s: flat lines mean the number held from pass to pass.
// Hidden on phones, where its labels would be too small to read; the bars carry the same data.
function PassLines({ id, label }: { id: string; label: string }) {
  const series = engines.flatMap(([e, v]) => (v.p50_median_of_passes[id] ? [{ e, pts: v.p50_median_of_passes[id].per_pass }] : []));
  const max = Math.max(...series.flatMap((s) => s.pts.filter((p): p is number => p != null)));
  const W = 900, H = 240, L = 52, R = 150, T = 14, B = 32;
  const x = (i: number) => L + (i * (W - L - R)) / 2;
  const y = (v: number) => T + (1 - v / max) * (H - T - B);
  const ticks = [0, max / 2, max];
  return (
    <figure className="hidden rounded-card border border-line bg-raised p-5 md:col-span-2 md:block">
      <figcaption className="flex items-baseline justify-between">
        <span className="text-sm font-semibold">{label}, pass by pass</span>
        <span className="text-xs text-faint">ms, lower is better</span>
      </figcaption>
      <svg viewBox={`0 0 ${W} ${H}`} className="mt-3 h-auto w-full" role="img" aria-label={`${label} p50 in each of three passes, per engine`}>
        <g fontSize="13" fill="var(--faint)" fontFamily="var(--font-mono)">
          {ticks.map((t) => (
            <g key={t}>
              <line x1={L} x2={W - R} y1={y(t)} y2={y(t)} stroke="var(--line)" />
              <text x={L - 6} y={y(t) + 4} textAnchor="end">{t.toFixed(0)}</text>
            </g>
          ))}
          {[1, 2, 3].map((p, i) => (
            <text key={p} x={x(i)} y={H - 8} textAnchor="middle">pass {p}</text>
          ))}
        </g>
        {series.map(({ e, pts }) => {
          const on = e === 'noodle';
          const stroke = on ? 'var(--accent)' : 'var(--faint)';
          const ok = pts.map((p, i) => (p == null ? null : ([x(i), y(p)] as const))).filter((p) => p != null);
          const last = ok.at(-1);
          return (
            <g key={e} opacity={on ? 1 : 0.7}>
              <polyline points={ok.map(([a, b]) => `${a},${b}`).join(' ')} fill="none" stroke={stroke} strokeWidth={on ? 2.5 : 1.5} />
              {ok.map(([a, b]) => <circle key={a} cx={a} cy={b} r={on ? 3.5 : 2.5} fill={stroke} />)}
              {last ? <text x={last[0] + 8} y={last[1] + 4} fontSize="14" fontWeight={on ? 600 : 400} fill={on ? 'var(--ink)' : 'var(--muted)'}>{name(e)}</text> : null}
            </g>
          );
        })}
      </svg>
      <ChartFoot caption="Each point is one pass's p50 of 30 runs." source={SOURCE} />
    </figure>
  );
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
      <PassLines id="cli.run" label="docker run" />
    </div>
  );
}
