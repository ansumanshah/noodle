'use client';
import { useEffect, useRef, useState } from 'react';
import type { PaperScene, ProductId } from './paper/scene';

// The hero's paper diorama. Everyone first gets the pre-rendered still of the same scene (the LCP image).
// Large screens with WebGL and motion allowed then load three.js after first paint and run the live scene
// over the still, only while the hero is on screen and the tab is visible.
export const PRODUCT_EVENT = 'noodle:product';

function canRunLive() {
  if (!matchMedia('(min-width: 1100px)').matches || matchMedia('(prefers-reduced-motion: reduce)').matches) return false;
  try {
    return !!document.createElement('canvas').getContext('webgl2');
  } catch {
    return false;
  }
}

export function PaperHero() {
  const canvas = useRef<HTMLCanvasElement>(null);
  const [live, setLive] = useState(false);

  useEffect(() => {
    const el = canvas.current;
    const band = el?.parentElement;
    if (!el || !band) return;
    if (process.env.NODE_ENV === 'development') {
      // Renders the static fallback: `__paperStill(2400, 1340)` returns a WebP data URL of the current theme.
      (window as unknown as { __paperStill: unknown }).__paperStill = async (w: number, h: number) => {
        const { createPaperScene } = await import('./paper/scene');
        const c = document.createElement('canvas');
        Object.assign(c.style, { position: 'fixed', left: '-9999px', width: `${w}px`, height: `${h}px` });
        document.body.append(c);
        const s = createPaperScene(c, 'containers');
        const url = s.still(w, h);
        s.dispose();
        c.remove();
        return url;
      };
    }
    if (!canRunLive()) return;

    let scene: PaperScene | null = null;
    let disposed = false;
    let onScreen = false;
    let product: ProductId = 'containers';
    const sync = () => {
      if (!scene) return;
      if (onScreen && !document.hidden) scene.start();
      else scene.stop();
    };
    const io = new IntersectionObserver(([entry]) => {
      onScreen = entry.isIntersecting;
      sync();
    });
    const onProduct = (e: Event) => {
      product = (e as CustomEvent<ProductId>).detail;
      scene?.setProduct(product);
    };
    const theme = new MutationObserver(() => scene?.setTheme());

    const load = async () => {
      const { createPaperScene } = await import('./paper/scene');
      if (disposed) return;
      scene = createPaperScene(el, product);
      setLive(true);
      io.observe(band);
      theme.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
      sync();
    };
    window.addEventListener(PRODUCT_EVENT, onProduct);
    document.addEventListener('visibilitychange', sync);
    // After first paint and the page's own load, when the main thread is idle.
    const idle = () => ('requestIdleCallback' in window ? requestIdleCallback(() => void load(), { timeout: 2500 }) : setTimeout(() => void load(), 1200));
    if (document.readyState === 'complete') idle();
    else window.addEventListener('load', idle, { once: true });

    return () => {
      disposed = true;
      window.removeEventListener('load', idle);
      window.removeEventListener(PRODUCT_EVENT, onProduct);
      document.removeEventListener('visibilitychange', sync);
      io.disconnect();
      theme.disconnect();
      scene?.dispose();
    };
  }, []);

  return (
    <>
      {(['dark', 'light'] as const).map((theme) => {
        const base = theme === 'light' ? '/media/paper-hero-light' : '/media/paper-hero';
        return (
          <img
            key={theme}
            src={`${base}.webp`}
            srcSet={`${base}-1200.webp 1200w, ${base}.webp 2400w`}
            sizes="(min-width: 1100px) 72vw, 100vw"
            alt=""
            className={`hero-art-img hero-art-${theme}`}
            style={live ? { visibility: 'hidden' } : undefined}
          />
        );
      })}
      <canvas ref={canvas} aria-hidden="true" className="hero-art-img hero-paper" hidden={!live} />
    </>
  );
}
