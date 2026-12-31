import Link from 'next/link';
import coding from '../../../public/data/m4-coding.json';

const names: Record<string, string> = { 'lfm3-1.7b': 'LFM3 1.7B', 'nanbeige4.3-3b': 'Nanbeige 4.3 3B' };
const runs = [...coding.results].sort((a, b) => b.decodeTps - a.decodeTps);
const maxSpeed = Math.ceil(runs[0].decodeTps / 10) * 10;

export function ModelMeasurements({ details = false }: { details?: boolean }) {
  return (
    <section id="models" aria-labelledby="coding-title" className="shell tone-models mt-16 scroll-mt-24 md:mt-24">
      <p className="eyebrow">Mac mini M4 · 16 GB · {coding.results.length} runs</p>
      <h2 id="coding-title" className="display mt-3 max-w-[24ch] text-balance text-[clamp(2rem,4.4vw,3rem)]">How fast was it? Did the fix work?</h2>
      <p className="mt-4 max-w-2xl leading-relaxed text-muted">
        The fastest setup produced {runs[0].decodeTps} tokens per second. It solved {runs[0].solved} of {runs[0].total} short Python repairs. Check correctness alongside speed before you choose a coding model.
      </p>
      <div className="mt-8 overflow-hidden rounded-card border border-line bg-raised">
        <div aria-hidden="true" className="hidden grid-cols-[1.1fr_1fr_6rem_6rem] gap-6 border-b border-line px-6 py-4 text-sm text-muted md:grid">
          <span>Model &amp; engine</span><span>Median decode · tok/s</span><span className="text-right">Peak MB</span><span className="text-right">Solved</span>
        </div>
        <ul className="divide-y divide-line">
          {runs.map((r) => (
            <li key={[r.date, r.model, r.engine, r.version, r.cache, r.quant].join('/')} className="grid grid-cols-2 items-center gap-x-6 gap-y-3 px-5 py-5 tabular-nums md:grid-cols-[1.1fr_1fr_6rem_6rem] md:px-6">
              <div className="col-span-2 md:col-span-1">
                <a className="font-semibold hover:underline" href={r.sources[0]}>{names[r.model] ?? r.model}</a>
                <p className="mt-1 text-sm text-muted"><a href={r.sources[1]} className="hover:underline">{r.engine} {r.version}</a> · {r.cache}</p>
                {details && <p className="mt-1 text-xs text-muted">{r.date} · {r.seconds.toFixed(2)} s in requests · {r.firstPass} first try</p>}
              </div>
              <div className="col-span-2 flex items-center gap-3 md:col-span-1">
                <div className="h-2 flex-1 overflow-hidden rounded-full bg-[var(--p-soft)]">
                  <div className="h-full rounded-full bg-[var(--p-ink)]" style={{ width: (100 * r.decodeTps / maxSpeed) + '%' }} />
                </div>
                <span className="font-mono text-sm">{r.decodeTps.toFixed(2)}<span className="md:sr-only"> tok/s</span></span>
              </div>
              <span className="text-sm md:text-right">{r.peakFootprintMB}<span className="md:sr-only"> MB peak</span></span>
              <span className="text-right font-semibold">{r.solved}/{r.total}<span className="md:sr-only"> solved</span></span>
            </li>
          ))}
        </ul>
      </div>
      <p className="mt-4 max-w-3xl text-sm leading-relaxed text-muted">
        GGUF Q4_K_M · 4,096-token context · 128 tokens per attempt · one retry. Peak process footprint excludes reclaimable mapped weights. The separate 2,048-token unit tests determine Coding eligibility.
      </p>
      <div className="mt-5 flex flex-wrap gap-x-6 gap-y-3 text-sm font-medium text-[var(--p-ink)]">
        {details ? <Link href="/models/">Explore Noodle Models →</Link> : <Link href="/benchmarks/mac-mini-m4-16gb/">Method and full results →</Link>}
        <Link href="/docs/models/compare/">How For You scores fixes →</Link>
        <a href="/data/m4-coding.json">Download results (JSON) ↓</a>
      </div>
    </section>
  );
}
