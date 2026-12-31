import Link from 'next/link';
import sql from '../../../public/data/m4-sqlite.json';

export function SQLiteMeasurement({ details = false }: { details?: boolean }) {
  const stats = [
    [sql.rows.toLocaleString('en-US'), 'Sample orders'],
    [sql.medianMs.toFixed(1) + ' ms', 'Median query time'],
    [sql.p95Ms.toFixed(1) + ' ms', '95th percentile'],
  ];

  return (
    <section aria-labelledby="sqlite-title" id="sqlite" className="shell tone-data mt-16 scroll-mt-24 md:mt-24">
      <p className="eyebrow">SQLite · Mac mini M4 · 16 GB</p>
      <h2 id="sqlite-title" className="display mt-3 max-w-[24ch] text-balance text-[clamp(2rem,4.4vw,3rem)]">Count orders and total sales by region.</h2>
      <dl className="mt-8 grid gap-6 rounded-card border border-line bg-raised p-6 sm:grid-cols-3 sm:p-8">
        {stats.map(([value, label]) => (
          <div key={label}>
            <dt className="text-sm text-muted">{label}</dt>
            <dd className="display mt-1 text-[clamp(1.9rem,4vw,3rem)] text-[var(--p-ink)] tabular-nums">{value}</dd>
          </div>
        ))}
      </dl>
      <p className="mt-5 max-w-3xl leading-relaxed text-muted">
        Noodle ran this query {sql.samplesMs.length} times after {sql.warmups} warm-ups in a debug build. The test checked all {sql.groups} groups each time. These timings cover a local SQLite file with generated data. A remote database adds network and server latency.
      </p>
      {details && (
        <>
          <pre className="mt-5 overflow-x-auto rounded-panel bg-surface p-5 font-mono text-sm leading-6"><code>{sql.query.replace(/ (FROM|GROUP BY|ORDER BY) /g, '\n$1 ')}</code></pre>
          <p className="mt-4 max-w-3xl text-sm leading-relaxed text-muted">
            Measured on {sql.date} with macOS {sql.macos}. The timer starts when the app submits SQL and stops when its console receives the result. It excludes database setup, window rendering, CSV export and AI. The median averages the middle pair. The 95th percentile is the 29th sorted observation.
          </p>
        </>
      )}
      <div className="mt-5 flex flex-wrap gap-x-6 gap-y-3 text-sm font-medium text-[var(--p-ink)]">
        {details ? <Link href="/data/">Explore Noodle Databases →</Link> : <Link href="/benchmarks/mac-mini-m4-16gb/#sqlite">Query and test method →</Link>}
        <a href="/data/m4-sqlite.json">Download timings (JSON) ↓</a>
      </div>
    </section>
  );
}
