'use client';
import Link from 'next/link';
import { useEffect, useRef, useState, type KeyboardEvent } from 'react';
import type { Shot } from '@/lib/media';
import type { Stat } from '@/lib/product-pages';
import type { Product } from '@/lib/site';
import { PRODUCT_EVENT } from './PaperHero';
import { ProductIcon } from './ProductIcon';

export interface HeroScreen {
  id: Product['id'];
  label: string;
  caption: string;
  shot: Shot;
  alt: string;
  stats: Stat[];
}

interface HeroScreensProps {
  screens: HeroScreen[];
}

const TAB_SUBTITLES: Record<Product['id'], string> = {
  models: 'Private AI on your Mac',
  containers: 'docker run in 14.7 ms',
  runners: 'Your Mac runs CI jobs',
};

const PHASE_LABELS: Record<Product['id'], [string, string, string]> = {
  models: ['Library · Picking Gemma 4 E2B', 'Chat · Asking about a lease PDF', 'Streaming reply · 0 bytes sent'],
  containers: ['Terminal · docker run in 14.7 ms', 'Noodle · Live Compose stack', 'Idle · VM asleep, 7 MB'],
  runners: ['Workflow · One-line switch', 'Running · Ephemeral arm64 container', 'Done · Container removed'],
};

const CYCLE_MS = 10500;
const TICK_MS = 100;

function phaseFromProgress(p: number): 0 | 1 | 2 {
  if (p < 0.32) return 0;
  if (p < 0.65) return 1;
  return 2;
}

function Cursor({ x, y, tip }: { x: number; y: number; tip?: string }) {
  return (
    <div
      className="mac-cursor pointer-events-none absolute top-0 left-0 z-30"
      style={{ transform: `translate(${x}px, ${y}px)` }}
      aria-hidden="true"
    >
      <svg width="20" height="24" viewBox="0 0 20 24" fill="none">
        <path
          d="M2 2L17 12.5L10.5 13.8L7.2 20.5L2 2Z"
          fill="#ffffff"
          stroke="#0d1016"
          strokeWidth="1.8"
          strokeLinejoin="round"
        />
      </svg>
      {tip ? (
        <span className="ml-4 -mt-1 inline-block whitespace-nowrap rounded-md border border-white/15 bg-[#11151f]/95 px-2.5 py-1 text-[12px] font-medium text-white shadow-lg">
          {tip}
        </span>
      ) : null}
    </div>
  );
}

function TrafficLights() {
  return (
    <div className="flex items-center gap-2" aria-hidden="true">
      <span className="size-3 rounded-full bg-[#ff5f57]" />
      <span className="size-3 rounded-full bg-[#febc2e]" />
      <span className="size-3 rounded-full bg-[#28c840]" />
    </div>
  );
}

function ModelsStage({ phase, onAdvance }: { phase: 0 | 1 | 2; onAdvance: () => void }) {
  const showChat = phase >= 1;
  const replyFull = '12 months at $2,150 a month, deposit of one month. You need 60 days of notice to leave, and pets need written approval.';
  const cursorPos = phase === 0 ? { x: 945, y: 232, tip: 'Click Start' } : phase === 1 ? { x: 890, y: 585, tip: 'Send locally' } : { x: 920, y: 615, tip: undefined };

  return (
    <>
      <div className="mac-win absolute top-[62px] left-[76px] flex h-[600px] w-[1048px] flex-col overflow-hidden rounded-[14px] border border-white/12 bg-[#161922] shadow-2xl">
        {/* Window top bar */}
        <div className="flex h-[46px] items-center justify-between border-b border-white/8 bg-[#1b1f2a] px-4">
          <div className="flex items-center gap-4">
            <TrafficLights />
            <div className="ml-4 flex items-center gap-1 rounded-lg bg-white/5 p-1 text-[12px] font-medium">
              <span className="rounded-md bg-[#4b4048] px-2.5 py-1 text-[#f8d1ed]">Models</span>
              <span className="px-2.5 py-1 text-white/50">Containers</span>
              <span className="px-2.5 py-1 text-white/50">Runners</span>
            </div>
          </div>
          <span className="rounded-md border border-white/10 bg-white/5 px-2.5 py-1 font-mono text-[11px] text-white/60">
            127.0.0.1:11345/v1
          </span>
        </div>

        {/* Body: Sidebar + Content */}
        <div className="flex min-h-0 flex-1">
          <div className="w-[210px] border-r border-white/8 bg-[#13161e] p-3 text-[13px]">
            {['Chat', 'Create', 'Library', 'Connections'].map((item) => {
              const active = (showChat && item === 'Chat') || (!showChat && item === 'Library');
              return (
                <div
                  key={item}
                  className={`mb-1 flex items-center justify-between rounded-lg px-3 py-2 font-medium ${
                    active ? 'bg-[#4b4048]/80 text-[#f8d1ed]' : 'text-white/60'
                  }`}
                >
                  <span>{item}</span>
                  {item === 'Library' ? <span className="text-[11px] text-white/40">14</span> : null}
                </div>
              );
            })}
          </div>

          <div className="relative flex flex-1 flex-col justify-between p-6">
            {!showChat ? (
              <div>
                <div className="flex items-center justify-between">
                  <div>
                    <div className="text-[18px] font-semibold text-white">Library</div>
                    <div className="text-[12px] text-white/50">Checked against this Mac&apos;s 16 GB unified memory</div>
                  </div>
                  <div className="rounded-lg border border-white/10 bg-white/5 px-3 py-1.5 text-[12px] text-white/60">
                    Search models
                  </div>
                </div>

                <div className="mt-5 overflow-hidden rounded-xl border border-white/10 bg-[#1c202b]">
                  {[
                    { name: 'Gemma 4 E2B', sub: 'Installed · Runs well', size: '3.35 GB', cta: '▶ Start', primary: true },
                    { name: 'Qwen 3.5 4B · 4-bit', sub: 'Installed · Runs well', size: '3.06 GB', cta: 'Start', primary: false },
                    { name: 'Inkling 2 Mini · 4-bit', sub: 'Ready to download · 32 GB+', size: '16.87 GB', cta: 'Download', primary: false },
                  ].map((m) => (
                    <div
                      key={m.name}
                      className={`flex items-center justify-between border-b border-white/6 px-4 py-3.5 last:border-b-0 ${
                        m.primary ? 'bg-white/[0.04]' : ''
                      }`}
                    >
                      <div>
                        <div className="text-[14px] font-semibold text-white">{m.name}</div>
                        <div className="text-[12px] text-white/55">{m.sub}</div>
                      </div>
                      <div className="flex items-center gap-4">
                        <span className="font-mono text-[12px] text-white/55">{m.size}</span>
                        <button
                          type="button"
                          onClick={onAdvance}
                          className={`rounded-lg px-3.5 py-1.5 text-[12px] font-semibold ${
                            m.primary
                              ? 'bg-[#2ea043] text-white shadow-sm'
                              : 'border border-white/12 bg-white/5 text-white/75'
                          }`}
                        >
                          {m.cta}
                        </button>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            ) : (
              <div className="flex h-full flex-col justify-between">
                <div className="space-y-4">
                  <div className="flex justify-end">
                    <div className="max-w-[520px] rounded-2xl bg-[#2a2f3d] px-4 py-3 text-[14px] text-white">
                      <span className="mb-2 flex w-fit items-center gap-2 rounded-lg bg-white/8 px-2.5 py-1.5 text-[12px] text-white/75">
                        <span className="rounded bg-[#f85149] px-1 text-[10px] font-bold text-white">PDF</span>
                        lease-2027.pdf · 14 pages
                      </span>
                      Summarise this lease. What do I pay, and how do I get out of it?
                    </div>
                  </div>
                  <div className="max-w-[600px] space-y-2">
                    <div className="flex items-center gap-2 text-[12px] font-semibold text-[#f8d1ed]">
                      <span className="size-2 rounded-full bg-[#3fb950]" />
                      Gemma 4 E2B
                      <span className="rounded bg-white/8 px-1.5 py-0.5 font-mono text-[11px] font-normal text-white/65">
                        Local · 0 bytes sent
                      </span>
                    </div>
                    <p className="text-[14px] leading-relaxed text-white/90">
                      {phase === 1 ? 'Thinking locally on Apple silicon…' : replyFull}
                    </p>
                  </div>
                </div>
                <div className="flex items-center justify-between rounded-xl border border-white/10 bg-[#1c202b] px-4 py-3 text-[13px] text-white/50">
                  <div className="flex items-center gap-2.5">
                    <span className="inline-flex items-center gap-1.5 rounded-md bg-white/8 px-2.5 py-1 text-[12px] font-medium text-white">
                      <span className="size-2 rounded-full bg-[#3fb950]" />
                      Gemma 4 E2B
                    </span>
                    <span>Ask a question…</span>
                  </div>
                  <span className="rounded-full bg-[#f5c2e7] px-2.5 py-1 text-[11px] font-semibold text-[#1a0510]">
                    ↑
                  </span>
                </div>
              </div>
            )}

            {/* Status footer */}
            <div className="mt-4 flex items-center justify-between border-t border-white/8 pt-3 font-mono text-[11px] text-white/50">
              <div className="flex items-center gap-3">
                <span className="inline-flex items-center gap-1.5 text-white/80">
                  <span className={`size-2 rounded-full ${showChat ? 'bg-[#3fb950]' : 'bg-white/30'}`} />
                  Gemma 4 E2B
                </span>
                <span>Linux VM · Asleep</span>
              </div>
              <span>~7 MB daemon · 0 wakeups/s</span>
            </div>
          </div>
        </div>
      </div>
      <Cursor x={cursorPos.x} y={cursorPos.y} tip={cursorPos.tip} />
    </>
  );
}

function ContainersStage({ phase }: { phase: 0 | 1 | 2 }) {
  const showTerminalFront = phase === 0;
  const isIdle = phase === 2;
  const cursorPos = phase === 0 ? { x: 430, y: 265, tip: '14.7 ms median' } : phase === 1 ? { x: 760, y: 245, tip: 'Local HTTPS, no sudo' } : { x: 240, y: 625, tip: 'VM sleeps automatically' };

  return (
    <>
      {/* Noodle Containers window */}
      <div
        className="mac-win absolute top-[62px] left-[76px] flex h-[600px] w-[1048px] flex-col overflow-hidden rounded-[14px] border border-white/12 bg-[#161922] shadow-2xl"
        style={{ opacity: showTerminalFront ? 0.55 : 1, transform: showTerminalFront ? 'scale(0.985)' : 'scale(1)' }}
      >
        <div className="flex h-[46px] items-center justify-between border-b border-white/8 bg-[#1b1f2a] px-4">
          <div className="flex items-center gap-4">
            <TrafficLights />
            <div className="ml-4 flex items-center gap-1 rounded-lg bg-white/5 p-1 text-[12px] font-medium">
              <span className="px-2.5 py-1 text-white/50">Models</span>
              <span className="rounded-md bg-[#334549] px-2.5 py-1 text-[#a6e5f0]">Containers</span>
              <span className="px-2.5 py-1 text-white/50">Runners</span>
            </div>
          </div>
          <span className="rounded-md border border-[#89dceb]/25 bg-[#334549]/60 px-2.5 py-1 font-mono text-[11px] text-[#a6e5f0]">
            361 KB Zig PID 1
          </span>
        </div>

        <div className="flex min-h-0 flex-1">
          <div className="w-[210px] border-r border-white/8 bg-[#13161e] p-3 text-[13px]">
            {['Overview', 'Containers', 'Compose', 'Images', 'Volumes', 'Networks'].map((item) => (
              <div
                key={item}
                className={`mb-1 rounded-lg px-3 py-2 font-medium ${
                  item === 'Containers' ? 'bg-[#334549]/80 text-[#a6e5f0]' : 'text-white/55'
                }`}
              >
                {item}
              </div>
            ))}
          </div>

          <div className="flex flex-1 flex-col justify-between p-6">
            <div>
              <div className="flex items-center justify-between">
                <div className="text-[18px] font-semibold text-white">my-app</div>
                <span className="font-mono text-[12px] text-white/55">
                  {isIdle ? '0 running · VM asleep' : '3 running · docker compose'}
                </span>
              </div>

              <div className="mt-4 overflow-hidden rounded-xl border border-white/10 bg-[#1c202b]">
                {[
                  { name: 'api', image: 'node:22-alpine', url: 'https://api.localhost', mem: '42 MB' },
                  { name: 'postgres', image: 'postgres:17-alpine', url: '5432', mem: '28 MB' },
                  { name: 'redis', image: 'redis:7-alpine', url: '6379', mem: '9 MB' },
                ].map((c) => (
                  <div key={c.name} className="flex items-center justify-between border-b border-white/6 px-4 py-3.5 last:border-b-0">
                    <div className="flex items-center gap-3">
                      <span className={`size-2.5 rounded-full ${isIdle ? 'bg-white/25' : 'bg-[#3fb950]'}`} />
                      <div>
                        <div className="text-[14px] font-semibold text-white">{c.name}</div>
                        <div className="font-mono text-[12px] text-white/50">{c.image}</div>
                      </div>
                    </div>
                    <div className="flex items-center gap-5 font-mono text-[12px]">
                      <span className={isIdle ? 'text-white/35' : 'text-[#a6e5f0]'}>{c.url}</span>
                      <span className="text-white/50">{isIdle ? 'stopped' : c.mem}</span>
                    </div>
                  </div>
                ))}
              </div>
            </div>

            <div className="flex items-center justify-between border-t border-white/8 pt-3 font-mono text-[11px]">
              <span className={`inline-flex items-center gap-2 ${isIdle ? 'text-[#a6e5f0]' : 'text-white/75'}`}>
                <span className={`size-2 rounded-full ${isIdle ? 'bg-white/40' : 'bg-[#3fb950]'}`} />
                {isIdle ? 'Linux VM · Asleep (~7 MB daemon · 0 wakeups/s)' : 'Linux VM · Running (4 vCPU, 2 GiB)'}
              </span>
              <span className="text-white/50">context: noodle</span>
            </div>
          </div>
        </div>
      </div>

      {/* Floating Terminal on Phase 0 */}
      {showTerminalFront ? (
        <div className="mac-win absolute top-[150px] left-[220px] w-[760px] overflow-hidden rounded-[12px] border border-white/15 bg-[#0e1118]/95 shadow-2xl">
          <div className="flex h-[38px] items-center justify-between border-b border-white/8 bg-[#181c26] px-4">
            <TrafficLights />
            <span className="font-mono text-[11px] text-white/55">zsh — ~/project</span>
            <span className="w-10" />
          </div>
          <div className="space-y-2.5 p-5 font-mono text-[13.5px] leading-relaxed">
            <div>
              <span className="text-[#a6e5f0]">$</span> docker run --rm alpine echo hello
            </div>
            <div className="flex items-center gap-3 text-white/85">
              <span>hello</span>
              <span className="rounded-md bg-[#334549] px-2 py-0.5 text-[11px] font-semibold text-[#a6e5f0]">
                14.7 ms
              </span>
              <span className="text-[11px] text-white/45">Docker Desktop: 124 ms</span>
            </div>
            <div className="pt-2">
              <span className="text-[#a6e5f0]">$</span> docker compose up -d
            </div>
            <div className="text-[#a6e3a1]">
              ✔ Container my-app-api Started · https://api.localhost
            </div>
          </div>
        </div>
      ) : null}

      <Cursor x={cursorPos.x} y={cursorPos.y} tip={cursorPos.tip} />
    </>
  );
}

function RunnersStage({ phase }: { phase: 0 | 1 | 2 }) {
  const showDiff = phase === 0;
  const done = phase === 2;
  const cursorPos = phase === 0 ? { x: 640, y: 295, tip: 'One-line workflow change' } : phase === 1 ? { x: 780, y: 255, tip: 'Fresh arm64 container' } : { x: 860, y: 255, tip: 'Removed after job' };

  return (
    <>
      <div
        className="mac-win absolute top-[62px] left-[76px] flex h-[600px] w-[1048px] flex-col overflow-hidden rounded-[14px] border border-white/12 bg-[#161922] shadow-2xl"
        style={{ opacity: showDiff ? 0.55 : 1, transform: showDiff ? 'scale(0.985)' : 'scale(1)' }}
      >
        <div className="flex h-[46px] items-center justify-between border-b border-white/8 bg-[#1b1f2a] px-4">
          <div className="flex items-center gap-4">
            <TrafficLights />
            <div className="ml-4 flex items-center gap-1 rounded-lg bg-white/5 p-1 text-[12px] font-medium">
              <span className="px-2.5 py-1 text-white/50">Models</span>
              <span className="px-2.5 py-1 text-white/50">Containers</span>
              <span className="rounded-md bg-[#3a4738] px-2.5 py-1 text-[#bceab8]">Runners</span>
            </div>
          </div>
          <span className="font-mono text-[11px] text-white/55">Private repos only by default</span>
        </div>

        <div className="flex min-h-0 flex-1">
          <div className="w-[210px] border-r border-white/8 bg-[#13161e] p-3 text-[13px]">
            {['Overview', 'Repos', 'Jobs', 'Caches'].map((item) => (
              <div
                key={item}
                className={`mb-1 rounded-lg px-3 py-2 font-medium ${
                  item === 'Overview' ? 'bg-[#3a4738]/80 text-[#bceab8]' : 'text-white/55'
                }`}
              >
                {item}
              </div>
            ))}
          </div>

          <div className="flex flex-1 flex-col justify-between p-6">
            <div className="space-y-4">
              <div className="flex items-center justify-between rounded-xl border border-white/10 bg-[#1c202b] p-4">
                <div className="flex items-center gap-3">
                  <span className="flex size-8 items-center justify-center rounded-full bg-[#3a4738] text-[14px] text-[#bceab8]">
                    ✓
                  </span>
                  <div>
                    <div className="text-[15px] font-semibold text-white">
                      {done ? 'Waiting for jobs' : 'Running 1 job on this Mac'}
                    </div>
                    <div className="text-[12px] text-white/55">
                      {done ? 'Ephemeral container removed · 0 idle wakeups' : 'ansumanshah/localmodel.run · CI / build'}
                    </div>
                  </div>
                </div>
                <span className="rounded-full bg-[#2ea043] px-3 py-1 text-[11px] font-semibold text-white">
                  {done ? 'Passed · 24 s' : 'Running'}
                </span>
              </div>

              <div className="rounded-xl border border-white/10 bg-[#1c202b] p-4 font-mono text-[12.5px]">
                <div className="mb-2 text-[11px] uppercase tracking-wider text-white/45">Steps</div>
                {[
                  { label: 'checkout', time: '1.2 s' },
                  { label: 'bun install --frozen-lockfile', time: '3.8 s' },
                  { label: 'bun test && bun run build', time: '18.6 s' },
                ].map((s) => (
                  <div key={s.label} className="flex items-center justify-between py-1.5">
                    <span className="text-white/85">
                      <span className="mr-2 text-[#a6e3a1]">✓</span>
                      {s.label}
                    </span>
                    <span className="text-white/45">{s.time}</span>
                  </div>
                ))}
              </div>
            </div>

            <div className="flex items-center justify-between border-t border-white/8 pt-3 font-mono text-[11px] text-white/50">
              <span>runs-on: [self-hosted, noodle]</span>
              <span>Linux arm64 · macOS Xcode</span>
            </div>
          </div>
        </div>
      </div>

      {showDiff ? (
        <div className="mac-win absolute top-[170px] left-[240px] w-[720px] overflow-hidden rounded-[12px] border border-white/15 bg-[#0e1118]/95 shadow-2xl">
          <div className="flex h-[38px] items-center justify-between border-b border-white/8 bg-[#181c26] px-4">
            <TrafficLights />
            <span className="font-mono text-[11px] text-white/55">.github/workflows/ci.yml</span>
            <span className="w-10" />
          </div>
          <pre className="p-5 font-mono text-[14px] leading-relaxed">
            <code>
              <span className="block text-white/50">jobs:</span>
              <span className="block text-white/50">  build:</span>
              <span className="block bg-[#f38ba8]/10 px-2 text-[#f38ba8]">-   runs-on: ubuntu-latest</span>
              <span className="block bg-[#a6e3a1]/12 px-2 text-[#a6e3a1]">+   runs-on: [self-hosted, noodle]</span>
            </code>
          </pre>
        </div>
      ) : null}

      <Cursor x={cursorPos.x} y={cursorPos.y} tip={cursorPos.tip} />
    </>
  );
}

export function HeroScreens({ screens }: HeroScreensProps) {
  const [active, setActive] = useState(0);
  const [paused, setPaused] = useState(false);
  const [hoverPaused, setHoverPaused] = useState(false);
  const [elapsed, setElapsed] = useState(0);
  const [scale, setScale] = useState(1040 / 1200);
  const tabRefs = useRef<(HTMLButtonElement | null)[]>([]);
  const root = useRef<HTMLDivElement>(null);
  const stageShell = useRef<HTMLDivElement>(null);
  const [seen, setSeen] = useState(false);
  const [reduce, setReduce] = useState(false);

  useEffect(() => {
    setReduce(matchMedia('(prefers-reduced-motion: reduce)').matches);
    const el = root.current;
    if (!el) return;
    const io = new IntersectionObserver(([e]) => setSeen(e.isIntersecting), { threshold: 0.25 });
    io.observe(el);
    return () => io.disconnect();
  }, []);

  useEffect(() => {
    const el = stageShell.current;
    if (!el) return;
    const update = () => {
      const w = el.clientWidth;
      if (w > 0) setScale(w / 1200);
    };
    update();
    const ro = new ResizeObserver(update);
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  useEffect(() => {
    if (paused || hoverPaused || reduce || !seen) return;
    const id = setInterval(() => {
      if (document.hidden) return;
      setElapsed((prev) => {
        const next = prev + TICK_MS;
        if (next >= CYCLE_MS) {
          setActive((i) => (i + 1) % screens.length);
          return 0;
        }
        return next;
      });
    }, TICK_MS);
    return () => clearInterval(id);
  }, [paused, hoverPaused, reduce, seen, screens.length]);

  useEffect(() => {
    window.dispatchEvent(new CustomEvent(PRODUCT_EVENT, { detail: screens[active].id }));
  }, [active, screens]);

  const pick = (index: number) => {
    setActive(index);
    setElapsed(0);
  };

  const selectTab = (index: number) => {
    pick(index);
    tabRefs.current[index]?.focus();
  };

  const onKeyDown = (e: KeyboardEvent<HTMLButtonElement>, i: number) => {
    let next = -1;
    if (e.key === 'ArrowRight') next = (i + 1) % screens.length;
    else if (e.key === 'ArrowLeft') next = (i - 1 + screens.length) % screens.length;
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = screens.length - 1;
    if (next < 0) return;
    e.preventDefault();
    selectTab(next);
  };

  const current = screens[active];
  const progress = reduce ? 1 : elapsed / CYCLE_MS;
  const phase: 0 | 1 | 2 = reduce ? 2 : phaseFromProgress(progress);
  const phaseLabel = PHASE_LABELS[current.id][phase];
  const isPlaying = !paused && !hoverPaused && !reduce;

  return (
    <div
      ref={root}
      className="mx-auto max-w-[1040px]"
      onPointerEnter={() => setHoverPaused(true)}
      onPointerLeave={() => setHoverPaused(false)}
      onFocus={() => setHoverPaused(true)}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget)) setHoverPaused(false);
      }}
    >
      {/* 3 product tabs with progress ring */}
      <div
        role="tablist"
        aria-label="Interactive product demos"
        className="grid grid-cols-1 gap-2.5 sm:grid-cols-3"
      >
        {screens.map((s, i) => {
          const on = i === active;
          return (
            <button
              key={s.id}
              ref={(el) => {
                tabRefs.current[i] = el;
              }}
              type="button"
              role="tab"
              id={`screen-tab-${s.id}`}
              aria-selected={on}
              tabIndex={on ? 0 : -1}
              onClick={() => pick(i)}
              onKeyDown={(e) => onKeyDown(e, i)}
              className={`tone-${s.id} spring flex items-center justify-between rounded-card border px-4 py-3 text-left ${
                on
                  ? 'border-[var(--p)] bg-[var(--raised)] text-ink shadow-sm'
                  : 'border-line bg-[var(--surface)]/60 text-muted hover:border-[var(--line-strong)] hover:text-ink'
              }`}
            >
              <div className="flex items-center gap-3">
                <span
                  className="flex size-8 shrink-0 items-center justify-center rounded-panel"
                  style={{
                    background: on ? 'var(--p-soft)' : 'var(--raised)',
                    color: on ? 'var(--p-ink)' : 'var(--muted)',
                  }}
                >
                  <ProductIcon id={s.id} size={16} />
                </span>
                <div>
                  <div className="text-sm font-semibold leading-tight">{s.label}</div>
                  <div className="mt-0.5 text-xs text-muted">{TAB_SUBTITLES[s.id]}</div>
                </div>
              </div>
              {on ? (
                <span
                  role="button"
                  tabIndex={-1}
                  aria-label={paused ? 'Resume demo' : 'Pause demo'}
                  onClick={(e) => {
                    e.stopPropagation();
                    setPaused((p) => !p);
                  }}
                  className="relative flex size-7 shrink-0 items-center justify-center rounded-full"
                >
                  <svg className="absolute inset-0 -rotate-90" viewBox="0 0 28 28" aria-hidden="true">
                    <circle cx="14" cy="14" r="12" fill="none" stroke="var(--line)" strokeWidth="2" />
                    <circle
                      cx="14"
                      cy="14"
                      r="12"
                      fill="none"
                      stroke="var(--p)"
                      strokeWidth="2"
                      pathLength={100}
                      strokeDasharray={100}
                      strokeDashoffset={100 - Math.round(progress * 100)}
                    />
                  </svg>
                  <span className="text-[10px] text-ink">{paused ? '▶' : '❚❚'}</span>
                </span>
              ) : null}
            </button>
          );
        })}
      </div>

      {/* Live phase status line */}
      <div className="mt-4 mb-2 flex items-center justify-between px-1 text-xs text-muted">
        <span>
          {isPlaying ? 'Playing demo' : 'Paused'} · <strong className="font-medium text-ink">{current.label}</strong> · {phaseLabel}
        </span>
        <span className="hidden font-mono text-[11px] text-faint sm:inline">Click any tab or hover to pause</span>
      </div>

      {/* Constrained 1200x720 scaled macOS stage (no full-bleed background image) */}
      <div
        ref={stageShell}
        role="tabpanel"
        aria-labelledby={`screen-tab-${current.id}`}
        className="mac-stage-shell"
        style={{ height: Math.round(720 * scale) }}
      >
        <div className="mac-stage-inner" style={{ transform: `scale(${scale})` }}>
          {/* Subtle SVG wave wallpaper */}
          <svg
            className="pointer-events-none absolute inset-0 size-full opacity-35"
            viewBox="0 0 1200 720"
            preserveAspectRatio="none"
            aria-hidden="true"
          >
            <path d="M0 540 C 320 440, 740 640, 1200 470 L 1200 720 L 0 720 Z" fill="#182235" />
            <path d="M0 610 C 380 540, 820 680, 1200 560 L 1200 720 L 0 720 Z" fill="#121826" />
          </svg>

          {/* macOS menu bar + notch */}
          <div className="relative z-20 flex h-[30px] items-center justify-between bg-black/40 px-4 text-[12px] font-medium text-white/85 backdrop-blur-md">
            <div className="flex items-center gap-4">
              <span className="font-semibold text-white">Noodle</span>
              <span className="text-white/60">File</span>
              <span className="text-white/60">Edit</span>
              <span className="text-white/60">View</span>
              <span className="text-white/60">Window</span>
            </div>
            <div className="absolute top-0 left-1/2 h-[22px] w-[148px] -translate-x-1/2 rounded-b-[12px] bg-[#07090d]" aria-hidden="true" />
            <div className="flex items-center gap-3 text-[11px] text-white/75">
              <span className="inline-flex items-center gap-1.5">
                <span className="size-2 rounded-full bg-[#3fb950]" />
                Noodle
              </span>
              <span>Wed Dec 2 · 9:41 AM</span>
            </div>
          </div>

          {current.id === 'models' ? (
            <ModelsStage phase={phase} onAdvance={() => setElapsed(CYCLE_MS * 0.35)} />
          ) : null}
          {current.id === 'containers' ? <ContainersStage phase={phase} /> : null}
          {current.id === 'runners' ? <RunnersStage phase={phase} /> : null}
        </div>
      </div>

      <p className="mt-4 flex flex-wrap items-center justify-center gap-x-3 gap-y-1 text-sm text-muted">
        <span>{current.caption}</span>
        <Link href={`/${current.id}/`} className="font-medium text-[var(--accent-ink)] hover:underline">
          Explore {current.label} <span aria-hidden="true">→</span>
        </Link>
      </p>
    </div>
  );
}
