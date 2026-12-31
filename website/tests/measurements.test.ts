import { expect, test } from 'bun:test';
import coding from '../public/data/m4-coding.json';
import sql from '../public/data/m4-sqlite.json';

test('published SQLite statistics match the 30 recorded queries', () => {
  expect(sql).toMatchObject({ warmups: 5, rows: 100_000, groups: 10 });
  const times = [...sql.samplesMs].sort((a, b) => a - b);
  expect(times).toHaveLength(30);
  expect(times.every((t) => Number.isFinite(t) && t > 0)).toBe(true);
  expect(sql.medianMs).toBe(Number(((times[14] + times[15]) / 2).toFixed(1)));
  expect(sql.p95Ms).toBe(Number(times[Math.ceil(0.95 * times.length) - 1].toFixed(1)));
});

test('the short repair table uses one hardware profile and one generation budget', () => {
  const machine = { hardware: 'Mac16,10', memory: 16 * 1024 ** 3, chip: 'Apple M4', macos: sql.macos };
  expect(sql).toMatchObject(machine);
  expect(coding).toMatchObject({ ...machine, maxTokens: 128, retries: 1 });
  expect(coding.results.length).toBeGreaterThan(0);
  for (const run of coding.results) {
    expect(run).toMatchObject({ quant: 'Q4_K_M', context: 4096, total: 6, macos: sql.macos });
    expect(run.firstPass).toBeGreaterThanOrEqual(0);
    expect(run.firstPass).toBeLessThanOrEqual(run.solved);
    expect(run.solved).toBeLessThanOrEqual(run.total);
    expect(run.decodeTps).toBeGreaterThan(0);
    expect(run.peakFootprintMB).toBeGreaterThan(0);
    expect(run.sources.map((source) => new URL(source).origin)).toEqual(['https://huggingface.co', 'https://github.com']);
  }
});
