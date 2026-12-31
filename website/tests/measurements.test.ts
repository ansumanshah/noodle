import { expect, test } from 'bun:test';
import coding from '../public/data/m4-coding.json';
import sql from '../public/data/m4-sqlite.json';
import { models, profile, qualifies, repairs } from '../src/lib/bugfix';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { ModelMeasurements, ShortRepairs } from '../src/components/product/ModelMeasurements';

test('Coding lists the five requested families and never promotes the speed test', () => {
  const table = renderToStaticMarkup(createElement(ModelMeasurements));
  expect(models).toHaveLength(5);
  expect(table).toContain('Dory 2.0 4B');
  expect(table).toContain('OpenFrogNano 4B');
  for (const model of models) expect(table).toContain(model.name);
  expect(table).toContain('2,048 tokens');
  expect(table).not.toContain('m4-coding.json');
  expect(table).not.toContain('128 tokens');
  expect(table).not.toContain('LFM3');
  const earlier = renderToStaticMarkup(createElement(ShortRepairs));
  expect(earlier).toContain('<details');
  expect(earlier).toContain('128 tokens');
  expect(earlier).not.toContain(' open=');
  expect(table.includes('m4-bugfix.json')).toBe(repairs.length > 0);
});

test('coding results use six verified outcomes and both recommendation thresholds', () => {
  expect(qualifies({ solved: 6, first_pass: 3 })).toBe(false);
  expect(qualifies({ solved: 4, first_pass: 4 })).toBe(false);
  expect(qualifies({ solved: 5, first_pass: 4 })).toBe(true);
  for (const run of repairs) {
    const r = run.report;
    expect(run).toMatchObject({ hardware: 'Mac16,10', memory: 16 * 1024 ** 3, chip: 'Apple M4' });
    expect(r).toMatchObject({ model: run.receipt.logicalID, suite: 'python-bugfix-v1', max_tokens: 2048,
      context: 4096, total: 6, thinking: true, temperature: 0, seed: 7, constrained: false });
    expect(r.outcomes).toHaveLength(6);
    expect(r.outcomes.every((n) => [0, 1, 2].includes(n))).toBe(true);
    expect(r.outcomes.filter(Boolean)).toHaveLength(r.solved);
    expect(r.outcomes.filter((n) => n === 1)).toHaveLength(r.first_pass);
    expect(r.median_decode_tps).toBeGreaterThan(0);
    expect(r.swap_growth_mib).toBeLessThanOrEqual(192);
    expect(profile(run).setup).toContain(run.engine);
    expect(JSON.stringify(run)).not.toMatch(/"answer"|"prompt"|\/Users\/|\/Volumes\//);
  }
});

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
