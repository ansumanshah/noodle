'use client';
import { useEffect } from 'react';
import { track } from '@/lib/track';

// Counts clicks on any link to the DMG, wherever it sits on the page.
export function DownloadTracker() {
  useEffect(() => {
    const onClick = (e: MouseEvent) => {
      const a = e.target instanceof Element ? e.target.closest('a') : null;
      if (a?.href.endsWith('.dmg')) track({ event: 'download', asset: 'dmg' });
    };
    document.addEventListener('click', onClick);
    return () => document.removeEventListener('click', onClick);
  }, []);
  return null;
}
