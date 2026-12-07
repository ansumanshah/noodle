import type { TrackEvent } from './track-schema';

// Fire-and-forget count of an action. No cookies, no IDs; see "What the site counts" in the security doc.
export function track(e: TrackEvent) {
  if (typeof navigator === 'undefined' || /^(localhost|127\.0\.0\.1)$/.test(location.hostname)) return;
  navigator.sendBeacon('/api/event', JSON.stringify(e));
}
