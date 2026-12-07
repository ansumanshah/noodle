import { bandwidth, memories } from './model-fit';

export const trackEvents = ['pull_copy', 'download'] as const;
export const downloadAssets = ['dmg', 'brew'] as const;
export interface TrackEvent {
  event: (typeof trackEvents)[number];
  model?: string;
  chip?: string;
  mem?: number;
  asset?: (typeof downloadAssets)[number];
}

const modelId = /^[A-Za-z0-9._:/-]{1,120}$/;

// Returns the cleaned event, or null for anything outside the allowlist.
export function parseTrackEvent(input: unknown): TrackEvent | null {
  if (typeof input !== 'object' || input === null) return null;
  const { event, model, chip, mem, asset } = input as Record<string, unknown>;
  if (event === 'pull_copy') {
    if (typeof model !== 'string' || !modelId.test(model)) return null;
    if (typeof chip !== 'string' || !Object.hasOwn(bandwidth, chip)) return null;
    if (typeof mem !== 'number' || !(memories as readonly number[]).includes(mem)) return null;
    return { event, model, chip, mem };
  }
  if (event === 'download') {
    if (!(downloadAssets as readonly unknown[]).includes(asset)) return null;
    return { event, asset: asset as TrackEvent['asset'] };
  }
  return null;
}
