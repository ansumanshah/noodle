'use client';
import { useInView, useReducedMotion } from 'motion/react';
import Link from 'next/link';
import { useEffect, useRef, useState, type KeyboardEvent } from 'react';
import { Stats } from '@/components/product/Stats';
import type { Shot } from '@/lib/media';
import type { Stat } from '@/lib/product-pages';
import type { Product } from '@/lib/site';
import { PRODUCT_EVENT } from './PaperHero';
import { ProductIcon } from './ProductIcon';

export interface HeroScreen {
  id: Product['id'];
  label: string;
  caption: string;
  shot: Shot;
  alt: string;
  stats: Stat[];
}

interface HeroScreensProps {
  screens: HeroScreen[];
}

const ROTATE_MS = 6000;

// One app, three screens. Tabs follow ARIA tablist keyboard semantics (roving tabIndex, selection
// follows focus, border-based active underline). Opens on Containers and rotates until the visitor
// picks a tab, only while on screen; hover or focus pauses it, and Reduce Motion turns it off.
export function HeroScreens({ screens }: HeroScreensProps) {
  const [active, setActive] = useState(() => Math.max(0, screens.findIndex((s) => s.id === 'containers')));
  const [picked, setPicked] = useState(false);
  const [paused, setPaused] = useState(false);
  const tabRefs = useRef<(HTMLButtonElement | null)[]>([]);
  const root = useRef<HTMLDivElement>(null);
  const seen = useInView(root, { amount: 0.35 });
  const reduce = useReducedMotion();

  useEffect(() => {
    if (picked || paused || reduce || !seen) return;
    const id = setTimeout(() => {
      if (!document.hidden) setActive((i) => (i + 1) % screens.length);
    }, ROTATE_MS);
    return () => clearTimeout(id);
  }, [active, picked, paused, reduce, seen, screens.length]);

  // The hero's paper train slows at the stop for the product shown here.
  useEffect(() => {
    window.dispatchEvent(new CustomEvent(PRODUCT_EVENT, { detail: screens[active].id }));
  }, [active, screens]);

  const pick = (index: number) => {
    setPicked(true);
    setActive(index);
  };

  const selectTab = (index: number) => {
    pick(index);
    tabRefs.current[index]?.focus();
  };

  const onKeyDown = (e: KeyboardEvent<HTMLButtonElement>, i: number) => {
    let next = -1;
    if (e.key === 'ArrowRight') next = (i + 1) % screens.length;
    else if (e.key === 'ArrowLeft') next = (i - 1 + screens.length) % screens.length;
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = screens.length - 1;
    if (next < 0) return;
    e.preventDefault();
    selectTab(next);
  };

  const current = screens[active];

  return (
    <div
      ref={root}
      onPointerEnter={() => setPaused(true)}
      onPointerLeave={() => setPaused(false)}
      onFocus={() => setPaused(true)}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget)) setPaused(false);
      }}
    >
      <div
        role="tablist"
        aria-label="Product screens"
        className="tab-strip flex flex-nowrap items-center justify-start gap-1 overflow-x-auto sm:gap-2 pb-1 sm:justify-center"
      >
        {screens.map((s, i) => {
          const on = i === active;
          return (
            <button
              key={s.id}
              ref={(el) => {
                tabRefs.current[i] = el;
              }}
              type="button"
              role="tab"
              id={`screen-tab-${s.id}`}
              aria-selected={on}
              tabIndex={on ? 0 : -1}
              onClick={() => pick(i)}
              onKeyDown={(e) => onKeyDown(e, i)}
              className={`tone-${s.id} tab-btn chip-select spring press inline-flex h-control shrink-0 items-center gap-1.5 rounded-panel pr-2 pl-1 text-[0.8125rem] font-semibold sm:gap-2 sm:pr-3.5 sm:text-sm`}
            >
              <span className="chip-icon flex size-6 items-center justify-center rounded-control">
                <ProductIcon id={s.id} size={14} />
              </span>
              {s.label}
            </button>
          );
        })}
      </div>

      <Stats key={active} id={current.id} stats={current.stats} className="mt-7" />

      <div className="shot-stage mt-6 py-10">
        <div className="shot-float relative">
        {screens.map((s, i) => {
          const on = i === active;
          // Active tab is eager; hidden panels use fetchPriority="low" + lazy.
          const imgProps = {
            width: 2560,
            height: 1600,
            decoding: 'async' as const,
            alt: s.alt,
            loading: on ? ('eager' as const) : ('lazy' as const),
            fetchPriority: on ? undefined : ('low' as const),
          };
          return (
            <div
              key={s.id}
              role="tabpanel"
              aria-labelledby={`screen-tab-${s.id}`}
              hidden={!on}
              className={on ? 'tab-panel-in' : undefined}
            >
              <img {...imgProps} src={s.shot.light} className="shot-clip block aspect-[16/10] h-auto w-full object-cover object-top dark:hidden" />
              <img {...imgProps} src={s.shot.dark} className="shot-clip hidden aspect-[16/10] h-auto w-full object-cover object-top dark:block" />
            </div>
          );
          })}
          {/* The captures' dock icon is small at this size; a larger copy sits over it. */}
          <img src="/brand/icon/noodle-app-icon-256.png" alt="" aria-hidden="true" width={256} height={256} className="shot-icon" />
        </div>
      </div>

      <p className="mt-4 flex flex-wrap items-center justify-center gap-x-3 gap-y-1 text-sm text-muted">
        <span>{current.caption}</span>
        <Link href={`/${current.id}/`} className="font-medium text-[var(--accent-ink)] hover:underline">
          Explore {current.label} <span aria-hidden="true">→</span>
        </Link>
      </p>
    </div>
  );
}
