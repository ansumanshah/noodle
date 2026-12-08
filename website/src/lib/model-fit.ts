export type Tag = 'chat' | 'coding' | 'vision' | 'images';
export type Filter = 'all' | Tag | 'smallest';
export type Fit = 'well' | 'tight' | 'big';

export const families = ['m1', 'm2', 'm3', 'm4', 'm5', 'm6'] as const;
export const variants = ['base', 'pro', 'max', 'ultra'] as const;
export const memories = [8, 16, 24, 32, 48, 64, 96, 128, 192, 256, 512] as const;

// Memory bandwidth in GB/s per chip. Variants missing here do not exist.
export const bandwidth: Record<string, number> = {
  m1: 68, 'm1-pro': 200, 'm1-max': 400, 'm1-ultra': 800,
  m2: 100, 'm2-pro': 200, 'm2-max': 400, 'm2-ultra': 800,
  m3: 100, 'm3-pro': 150, 'm3-max': 400, 'm3-ultra': 819,
  m4: 120, 'm4-pro': 273, 'm4-max': 546,
  m5: 153, 'm5-pro': 307, 'm5-max': 614, 'm5-ultra': 1200,
  m6: 170,
};

export interface FitModel {
  id: string; // the `noodle model pull` id
  name: string;
  use: string;
  tags: Tag[];
  downloadGB: number;
  weightsGB?: number; // in memory, when it differs from the download
  activeGB?: number; // mixture-of-experts: weights read per word
  bandwidthUse?: number; // measured share of bandwidth when below the default 0.6
  streamsFromDiskMinGB?: number; // measured minimum memory when experts stream from disk; beats the formula
  experimental?: boolean;
  rank?: number; // top-pick order: lower wins; follows measured checks and what other Mac apps default to
}

// Sizes for catalog ids come from Sources/NoodleCLI/Commands/Models/ModelCatalog.swift.
export const models: FitModel[] = [
  { id: 'qwen3-0.6b-mlx', name: 'Qwen 3 0.6B', use: 'Tiny and instant. Fine for quick rewrites and simple questions.', tags: ['chat'], downloadGB: 0.35 },
  { id: 'qwen3.5-2b', name: 'Qwen 3.5 2B', use: 'Small and quick. Handy for short answers and summaries.', tags: ['chat'], downloadGB: 1.75, rank: 7 },
  { id: 'gemma4', name: 'Gemma 4 E2B', use: 'A friendly everyday chat model that stays light.', tags: ['chat'], downloadGB: 3.35, rank: 6 },
  { id: 'qwen3.5-4b', name: 'Qwen 3.5 4B', use: 'The balanced pick for most Macs: good answers, small footprint.', tags: ['chat', 'coding'], downloadGB: 2.9, rank: 4 },
  { id: 'gemma4-e4b', name: 'Gemma 4 E4B', use: 'Understands photos and screenshots as well as text.', tags: ['chat', 'vision'], downloadGB: 5.18, rank: 1 },
  { id: 'gemma4-12b', name: 'Gemma 4 12B', use: 'Sharper answers than the small models, and it understands images.', tags: ['chat', 'coding', 'vision'], downloadGB: 6.77, rank: 2 },
  { id: 'gemma4-26b-a4b', name: 'Gemma 4 26B-A4B', use: 'A large model that only wakes part of itself per word. Needs a lot of memory.', tags: ['chat', 'coding', 'vision'], downloadGB: 15.37, activeGB: 2.3, rank: 3 },
  { id: 'flux2-klein-4b', name: 'FLUX.2 klein 4B', use: 'Describe a picture, get a picture.', tags: ['images'], downloadGB: 4.62 },
  { id: 'hf.co/unsloth/Qwen3.5-9B-GGUF:Q4_K_M', name: 'Qwen 3.5 9B', use: 'Noticeably sharper writing, reasoning and code.', tags: ['chat', 'coding'], downloadGB: 5.7, rank: 5 },
  { id: 'bonsai2-27b', name: 'Bonsai 2 27B', use: 'A big model squeezed to 2 bits so it fits modest memory.', tags: ['chat', 'coding'], downloadGB: 8.61 },
  { id: 'hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S', name: 'Qwen4 35B-A3B 1-bit', use: 'A huge model at 1 bit that only wakes a few parts per word. Rough around the edges.', tags: ['chat', 'coding'], downloadGB: 21.3, weightsGB: 9.8, activeGB: 0.84, bandwidthUse: 0.21, streamsFromDiskMinGB: 16, experimental: true },
  { id: 'hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS', name: 'Qwen4 35B-A3B 2-bit', use: 'The same big model at 2 bits: sharper than 1-bit, needs 24 GB.', tags: ['chat', 'coding'], downloadGB: 23.4, weightsGB: 11.9, activeGB: 1.02, bandwidthUse: 0.21, streamsFromDiskMinGB: 24, experimental: true },
  { id: 'hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M', name: 'Qwen4 35B-A3B 4-bit', use: 'The big model at full strength for coding agents. Needs 48 GB.', tags: ['chat', 'coding'], downloadGB: 35.2, weightsGB: 23.7, activeGB: 2.04, bandwidthUse: 0.21, streamsFromDiskMinGB: 48, experimental: true },
];

export const usableGB = (mem: number) => Math.max(3, mem - 5);
export const neededGB = (m: FitModel) => (m.weightsGB ?? m.downloadGB) * 1.15 + 0.5;

export function fit(m: FitModel, mem: number): Fit {
  const need = neededGB(m);
  const usable = usableGB(mem);
  if (need <= 0.8 * usable) return 'well';
  if (need <= usable || (m.streamsFromDiskMinGB !== undefined && mem >= m.streamsFromDiskMinGB)) return 'tight';
  return 'big';
}

// Words per second, or null for models that do not write words.
export function speed(m: FitModel, chip: string): number | null {
  if (m.tags.includes('images')) return null;
  const bw = bandwidth[chip] ?? bandwidth.m4;
  const raw = (bw / (m.activeGB ?? m.weightsGB ?? m.downloadGB)) * (m.bandwidthUse ?? 0.6) * 0.75;
  return Math.max(5, Math.round(raw / 5) * 5);
}
