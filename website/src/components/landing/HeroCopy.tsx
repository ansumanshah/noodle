'use client';
import { useEffect, useState, type ReactNode } from 'react';
import type { Product } from '@/lib/site';
import { PRODUCT_EVENT } from './PaperHero';

interface HeroVariant {
  id: Product['id'];
  label: string;
  title: ReactNode;
  lede: string;
}

const VARIANTS: HeroVariant[] = [
  {
    id: 'models',
    label: 'Models',
    title: (
      <>
        Run AI on your Mac. <br className="max-sm:hidden" />
        <em>Pick a model, press Run.</em>
      </>
    ),
    lede: 'Gemma 4, Qwen and MLX on your own chip, plus Docker containers and CI runners. ~7 MB idle, no account.',
  },
  {
    id: 'containers',
    label: 'Containers',
    title: (
      <>
        Docker on your Mac. <br className="max-sm:hidden" />
        <em>14.7 ms, 7 MB idle.</em>
      </>
    ),
    lede: 'Same docker, Compose and Buildx commands in one Linux VM with a 361 KB Zig PID 1. Local models and CI runners built in.',
  },
  {
    id: 'runners',
    label: 'Runners',
    title: (
      <>
        Your Mac runs <br className="max-sm:hidden" />
        <em>your GitHub Actions.</em>
      </>
    ),
    lede: 'Change one line in a workflow for ephemeral arm64 Linux or native Xcode runners. Containers and local AI in the same app.',
  },
];

const ROTATE_MS = 12000;

export function HeroCopy() {
  const [index, setIndex] = useState(0);
  const [paused, setPaused] = useState(false);

  useEffect(() => {
    if (paused || matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    const id = setTimeout(() => {
      if (document.hidden) return;
      setIndex((prev) => {
        const choices = VARIANTS.map((_, i) => i).filter((i) => i !== prev);
        return choices[Math.floor(Math.random() * choices.length)];
      });
    }, ROTATE_MS);
    return () => clearTimeout(id);
  }, [index, paused]);

  useEffect(() => {
    window.dispatchEvent(new CustomEvent(PRODUCT_EVENT, { detail: VARIANTS[index].id }));
  }, [index]);

  const current = VARIANTS[index];

  return (
    <div
      onPointerEnter={() => setPaused(true)}
      onPointerLeave={() => setPaused(false)}
      onFocus={() => setPaused(true)}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget)) setPaused(false);
      }}
    >
      <div className="min-h-[12.5rem] sm:min-h-[13.5rem] md:min-h-[14.5rem]">
        <div key={current.id} className="hero-swap-in">
          <h1 id="hero-title" className="display mx-auto mt-3 max-w-[20ch] text-balance text-[clamp(2.4rem,5vw,4rem)] md:mx-0">
            {current.title}
          </h1>
          <p className="mx-auto mt-5 max-w-[48ch] text-[1.06rem] leading-relaxed text-muted md:mx-0">
            {current.lede}
          </p>
        </div>
      </div>
      <div className="mt-4 flex items-center justify-center gap-1.5 md:justify-start" role="tablist" aria-label="Hero highlights">
        {VARIANTS.map((v, i) => {
          const on = i === index;
          return (
            <button
              key={v.id}
              type="button"
              role="tab"
              aria-selected={on}
              onClick={() => setIndex(i)}
              className={`tone-${v.id} spring inline-flex items-center gap-1.5 rounded-full border px-2.5 py-0.5 text-[0.72rem] font-medium ${
                on ? 'border-[var(--p)] bg-[var(--p-soft)] text-[var(--p-ink)]' : 'border-line text-faint hover:text-muted'
              }`}
            >
              <span
                aria-hidden="true"
                className="size-1.5 rounded-full"
                style={{ background: on ? 'var(--p)' : 'var(--faint)' }}
              />
              {v.label}
            </button>
          );
        })}
      </div>
    </div>
  );
}
