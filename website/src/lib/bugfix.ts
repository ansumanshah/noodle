import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

export type RepairRun = {
  date: string;
  hardware: string;
  chip: string;
  memory: number;
  engine: string;
  receipt: { logicalID: string; bytes: number };
  packBytes: number;
  report: {
    model: string; server: string; cache: string; context: number; suite: string;
    cpu_moe: number | null; mapped_cpu?: boolean; max_tokens: number; first_pass: number;
    total: number; solved: number; median_decode_tps: number; seconds: number;
    peak_footprint: string; outcomes: number[]; swap_growth_mib: number;
  };
};

// The Swift app consumes the same replayed records. No build reads a user's benchmark home.
export const repairs: RepairRun[] = JSON.parse(readFileSync(
  resolve(process.cwd(), '../app/Sources/NoodleApp/Resources/m4-bugfix.json'), 'utf8',
));

export const models = [
  { name: 'OpenFrogNano 4B', packs: { 'hf.co/bartowski/Tiiny_OpenFrogNano-4B-GGUF:Q4_K_M': 'Q4_K_M' } },
  { name: 'Dory 2.0 4B', packs: { 'hf.co/niruai/NVIDIA-Nemotron-Labs-Dory2.0-4B-GGUF:Q4_K_M': 'Q4_K_M' } },
  { name: 'Gemma 4 E4B', packs: { 'gemma4-e4b': 'MLX 4-bit', 'hf.co/unsloth/gemma-4-E4B-it-GGUF:Q4_K_M': 'Q4_K_M' } },
  { name: 'Inkling 2 Mini', packs: { 'hf.co/unsloth/Inkling-2-Mini-GGUF:UD-IQ2_XXS': 'UD-IQ2_XXS' } },
  { name: 'Qwen 4 35B-A3B', packs: { 'hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S': 'UD-IQ1_S' } },
] satisfies { name: string; packs: Record<string, string> }[];

export function profile(run: RepairRun) {
  const r = run.report;
  const model = models.find((item) => Object.hasOwn(item.packs, r.model));
  if (!model) throw new Error('Unknown coding benchmark pack');
  const packs: Record<string, string | undefined> = model.packs;
  const device = r.mapped_cpu ? 'CPU mmap' : r.cpu_moe === null ? 'MLX' : r.cpu_moe === 0 ? 'GPU' : 'CPU MoE';
  return { name: model.name, setup: [packs[r.model], run.engine + ' ' + r.server, device, r.cache].join(' · ') };
}

export function qualifies(report: Pick<RepairRun['report'], 'solved' | 'first_pass'>) {
  return report.solved >= 5 && report.first_pass >= 4;
}
