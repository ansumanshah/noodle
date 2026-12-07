'use client';
import { useState } from 'react';
import { AnimatePresence, LazyMotion, MotionConfig, domAnimation, m } from 'motion/react';
import { useSearchParams } from 'next/navigation';
import { CopyButton } from '@/components/ui/CopyButton';
import { bandwidth, families, fit, memories, models, neededGB, speed, usableGB, variants, type Filter, type Fit, type FitModel } from '@/lib/model-fit';
import { siteConfig } from '@/lib/site';

const spring = { type: 'spring', stiffness: 320, damping: 30 } as const;
const filters: { id: Filter; label: string }[] = [
  { id: 'all', label: 'All' }, { id: 'chat', label: 'Chat' }, { id: 'coding', label: 'Coding' },
  { id: 'vision', label: 'Vision' }, { id: 'images', label: 'Images' }, { id: 'smallest', label: 'Smallest' },
];
const sections: { id: Fit; title: string }[] = [
  { id: 'well', title: 'Runs well' }, { id: 'tight', title: 'Tight fit' }, { id: 'big', title: 'Too big for this Mac' },
];
const cap = (s: string) => (s === 'base' ? 'Base' : s[0].toUpperCase() + s.slice(1));
const gb = (n: number) => `${n < 10 ? n.toFixed(1) : Math.round(n)} GB`;

function Segmented<T extends string | number>({ label, items, value, onPick }: { label: string; items: { id: T; text: string }[]; value: T; onPick: (id: T) => void }) {
  return (
    <div role="radiogroup" aria-label={label} className="flex max-w-full flex-wrap justify-center gap-1 rounded-panel border border-line bg-surface p-1">
      {items.map((i) => (
        <button
          key={i.id}
          type="button"
          role="radio"
          aria-checked={i.id === value}
          onClick={() => onPick(i.id)}
          className={`spring press h-[calc(var(--spacing-control)-8px)] min-w-10 rounded-control px-3 text-sm font-medium ${i.id === value ? 'bg-raised text-[var(--p-ink)] shadow-sm' : 'text-muted hover:text-ink'}`}
        >
          {i.text}
        </button>
      ))}
    </div>
  );
}

// Ranked picks first, then the bigger models, which tend to answer better.
const byRank = (a: FitModel, b: FitModel) => (a.rank ?? 99) - (b.rank ?? 99) || neededGB(b) - neededGB(a);

function Card({ model, chip, mem, lead }: { model: FitModel; chip: string; mem: number; lead?: boolean }) {
  const wps = speed(model, chip);
  const cmd = `noodle model pull ${model.id}`;
  return (
    <m.li layout="position" initial={{ opacity: 0, y: 8 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, scale: 0.97 }} transition={spring} className={`min-w-0 rounded-card border bg-raised p-5 ${lead ? 'border-[var(--p)] md:col-span-2' : 'border-line'}`}>
      {lead ? <p className="mb-2 text-xs font-semibold text-[var(--p-ink)]">Picked for your Mac</p> : null}
      <h3 className={lead ? 'display text-2xl' : 'text-lg font-semibold'}>{model.name}</h3>
      <p className="mt-1.5 text-[0.95rem] text-muted">{model.use}</p>
      <dl className="mt-4 grid grid-cols-3 gap-2 text-sm">
        {[['Download', gb(model.downloadGB)], ['Memory', gb(neededGB(model))], ['Speed', wps ? `~${wps} words/s` : 'Images']].map(([k, v]) => (
          <div key={k}><dt className="text-xs text-faint">{k}</dt><dd className="font-medium tabular-nums">{v}</dd></div>
        ))}
      </dl>
      <div className="mt-4 flex items-center justify-between gap-2">
        <ul className="flex flex-wrap gap-1.5">
          {[...model.tags, ...(model.experimental ? ['experimental'] : [])].map((t) => (
            <li key={t} className="rounded-full border border-line px-2.5 py-0.5 text-xs text-muted">{t}</li>
          ))}
        </ul>
        <span className="flex items-center gap-1 rounded-control bg-[var(--term-bg)] pl-3">
          <code className="hidden font-mono text-xs text-[var(--term-dim)] sm:inline">pull</code>
          <CopyButton text={cmd} label={`Copy ${cmd}`} event={{ event: 'pull_copy', model: model.id, chip, mem }} />
        </span>
      </div>
      {lead ? (
        // shortcut: the app has no model deep link yet, so this gets the app; switch to it once one exists.
        <a href={siteConfig.release.url} className="spring press hover-lift mt-4 inline-flex h-control items-center rounded-panel bg-ink px-4 text-sm font-medium text-paper">
          Get it in Noodle
        </a>
      ) : null}
    </m.li>
  );
}

export function FitPicker() {
  const params = useSearchParams();
  const rawChip = params.get('chip') ?? 'm4';
  const chip = rawChip in bandwidth ? rawChip : 'm4';
  const rawMem = Number(params.get('mem'));
  const mem = (memories as readonly number[]).includes(rawMem) ? rawMem : 16;
  const [family, variant = 'base'] = chip.split('-');
  const [filter, setFilter] = useState<Filter>('all');
  const [showBig, setShowBig] = useState(false);

  // replaceState keeps the picker instant; Next syncs useSearchParams with it.
  const set = (next: { chip?: string; mem?: number }) => {
    const q = new URLSearchParams(window.location.search);
    q.set('chip', next.chip ?? chip);
    q.set('mem', String(next.mem ?? mem));
    window.history.replaceState(null, '', `?${q}`);
  };
  const pickFamily = (f: string) => set({ chip: `${f}-${variant}` in bandwidth ? `${f}-${variant}` : f });

  const shown = models
    .filter((x) => (filter === 'all' ? true : filter === 'smallest' ? x.downloadGB <= 3.5 : x.tags.includes(filter)))
    .sort(byRank);
  const lead = shown.find((x) => fit(x, mem) === 'well') ?? shown.find((x) => fit(x, mem) === 'tight');
  const groups = sections.map((s) => ({ ...s, items: shown.filter((x) => x !== lead && fit(x, mem) === s.id) }));
  const count = (f: Fit) => shown.filter((x) => fit(x, mem) === f).length;
  const available = variants.filter((v) => bandwidth[v === 'base' ? family : `${family}-${v}`]);

  return (
    <LazyMotion features={domAnimation} strict>
      <MotionConfig reducedMotion="user" transition={spring}>
        <div className="flex flex-col items-center gap-3">
          <Segmented label="Chip" items={families.map((f) => ({ id: f, text: f.toUpperCase() }))} value={family as (typeof families)[number]} onPick={pickFamily} />
          <Segmented label="Chip variant" items={available.map((v) => ({ id: v, text: cap(v) }))} value={variant as (typeof variants)[number]} onPick={(v) => set({ chip: v === 'base' ? family : `${family}-${v}` })} />
          <div className="flex max-w-full items-center gap-2"><Segmented label="Memory in GB" items={memories.map((n) => ({ id: n, text: String(n) }))} value={mem as (typeof memories)[number]} onPick={(n) => set({ mem: n })} /><span aria-hidden="true" className="text-sm text-muted">GB</span></div>
          <div role="radiogroup" aria-label="Filter" className="mt-4 flex flex-wrap justify-center gap-2">
            {filters.map((f) => (
              <button key={f.id} type="button" role="radio" aria-checked={filter === f.id} onClick={() => setFilter(f.id)}
                className={`spring press h-[var(--spacing-chip)] rounded-full border px-3.5 text-sm ${filter === f.id ? 'border-[var(--p)] bg-[var(--p-soft)] text-[var(--p-ink)]' : 'border-line text-muted hover:text-ink'}`}>
                {f.label}
              </button>
            ))}
          </div>
        </div>

        <div className="mt-10 space-y-10" aria-live="polite">
          <p className="text-center text-sm text-muted tabular-nums">
            {count('well')} run well · {count('tight')} tight fit · about {usableGB(mem)} GB usable
          </p>
          {lead ? (
            <ul className="grid grid-cols-[minmax(0,1fr)] md:grid-cols-2">
              <Card key={lead.id} model={lead} chip={chip} mem={mem} lead />
            </ul>
          ) : null}
          {groups.map((g) => {
            if (!g.items.length) return null;
            if (g.id === 'big' && !showBig)
              return (
                <m.div layout="position" key={g.id} className="flex items-center justify-between rounded-card border border-dashed border-line px-5 py-4">
                  <p className="text-muted">{g.items.length} too big for this Mac</p>
                  <button type="button" onClick={() => setShowBig(true)} className="spring press rounded-control px-3 py-1 text-sm font-medium text-[var(--p-ink)] hover:underline">Show</button>
                </m.div>
              );
            return (
              <m.section layout="position" key={g.id} aria-label={g.title}>
                <h2 className="display text-2xl">{g.title}</h2>
                <ul className="mt-4 grid grid-cols-[minmax(0,1fr)] gap-4 md:grid-cols-2">
                  <AnimatePresence initial={false} mode="popLayout">
                    {g.items.map((x) => <Card key={x.id} model={x} chip={chip} mem={mem} />)}
                  </AnimatePresence>
                </ul>
              </m.section>
            );
          })}
          {!shown.length ? <p className="text-center text-muted">Nothing here yet.</p> : null}
        </div>
        <p className="mt-10 text-center text-sm text-faint">Speeds are estimates from memory bandwidth. Real speed varies with the model and the length of the chat.</p>
      </MotionConfig>
    </LazyMotion>
  );
}
