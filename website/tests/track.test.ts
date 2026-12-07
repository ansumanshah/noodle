import { expect, test } from 'bun:test';
import { parseTrackEvent } from '../src/lib/track-schema';

const pull = { event: 'pull_copy', model: 'qwen3.5-4b', chip: 'm4-pro', mem: 16 };

test('accepts known events', () => {
  expect(parseTrackEvent(pull)).toEqual(pull);
  expect(parseTrackEvent({ event: 'download', asset: 'dmg', junk: 1 })).toEqual({ event: 'download', asset: 'dmg' });
  expect(parseTrackEvent({ ...pull, model: 'org/model:q4_K.M' })).not.toBeNull();
});

test('rejects bad input', () => {
  for (const bad of [
    null, 'x', {}, { event: 'other' },
    { ...pull, model: 'a b' }, { ...pull, model: '' }, { ...pull, model: 'a'.repeat(121) },
    { ...pull, chip: 'm9' }, { ...pull, chip: '__proto__' }, { ...pull, mem: 12 }, { ...pull, mem: '16' },
    { event: 'download', asset: 'exe' }, { event: 'download' },
  ]) expect(parseTrackEvent(bad)).toBeNull();
});
