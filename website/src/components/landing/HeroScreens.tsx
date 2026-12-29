'use client';

import { useRef, useState, type KeyboardEvent } from 'react';
import type { Shot } from '@/lib/media';
import type { SectionId } from '@/lib/site';
import { Screenshot } from './Media';
import { PRODUCT_EVENT } from './PaperHero';

interface HeroScreen {
  id: SectionId;
  label: string;
  href: string;
  caption: string;
  alt: string;
  shot: Shot;
}

export function HeroScreens({ screens }: { screens: HeroScreen[] }) {
  const [active, setActive] = useState(0);
  const tabs = useRef<(HTMLButtonElement | null)[]>([]);

  function select(index: number) {
    setActive(index);
    // The paper scene has three stops. The sample database runs at the container stop.
    const id = screens[index].id;
    window.dispatchEvent(new CustomEvent(PRODUCT_EVENT, { detail: id === 'data' ? 'containers' : id }));
  }

  function navigate(event: KeyboardEvent<HTMLButtonElement>, index: number) {
    const count = screens.length;
    let next: number;
    switch (event.key) {
      case 'ArrowLeft': next = (index + count - 1) % count; break;
      case 'ArrowRight': next = (index + 1) % count; break;
      case 'Home': next = 0; break;
      case 'End': next = count - 1; break;
      default: return;
    }
    event.preventDefault();
    tabs.current[next]?.focus();
    select(next);
  }

  return (
    <>
      <div role="tablist" aria-label="App screens" className="mx-auto grid max-w-fit grid-cols-2 gap-1 rounded-panel border border-line bg-surface p-1 sm:grid-cols-4">
        {screens.map(({ id, label }, index) => (
          <button
            key={id}
            type="button"
            role="tab"
            id={`tab-${id}`}
            aria-selected={active === index}
            aria-controls={`screen-${id}`}
            tabIndex={active === index ? 0 : -1}
            ref={(tab) => { tabs.current[index] = tab; }}
            onKeyDown={(event) => navigate(event, index)}
            onClick={() => select(index)}
            className={`spring h-control rounded-control px-4 text-sm font-medium ${active === index ? 'bg-ink text-paper' : 'text-muted hover:text-ink'}`}
          >
            {label}
          </button>
        ))}
      </div>
      {screens.map((screen, index) => (
        <div
          key={screen.id}
          id={`screen-${screen.id}`}
          role="tabpanel"
          tabIndex={0}
          aria-labelledby={`tab-${screen.id}`}
          hidden={active !== index}
          className="mt-6"
        >
          {active === index && (
            <figure>
              <Screenshot shot={screen.shot} alt={screen.alt} />
              <figcaption className="mt-5 text-sm text-muted">
                {screen.caption}{' '}
                <a href={screen.href} className="font-medium text-ink underline underline-offset-4">
                  Explore {screen.label}
                </a>
              </figcaption>
            </figure>
          )}
        </div>
      ))}
      <p className="mt-2 text-xs text-faint">Noodle in demo mode with sample data</p>
    </>
  );
}
