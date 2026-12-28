import Link from 'next/link';
import { ChatDemo } from '@/components/motion/ChatDemo';
import { DownloadButton } from '@/components/site/DownloadButton';
import { Command } from '@/components/ui/Command';
import { Reveal } from '@/components/ui/Reveal';
import { models } from '@/lib/model-fit';
import { siteConfig } from '@/lib/site';

const link = 'font-medium text-[var(--accent-ink)] hover:underline';

interface HeadingProps {
  id: string;
  eyebrow: string;
  title: React.ReactNode;
  children?: React.ReactNode;
}

function Heading({ id, eyebrow, title, children }: HeadingProps) {
  return (
    <Reveal className="max-w-2xl">
      <p className="eyebrow">{eyebrow}</p>
      <h2 id={id} className="headline-mix mt-3 text-balance text-[clamp(2rem,4.4vw,3rem)]">
        {title}
      </h2>
      {children ? <p className="mt-4 text-muted">{children}</p> : null}
    </Reveal>
  );
}

// Small text links under a primary button: GitHub and the Homebrew install page.
export function SecondaryLinks({ className = '' }: { className?: string }) {
  return (
    <p className={`flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted ${className}`}>
      <a href={`https://github.com/${siteConfig.repo}`} className="underline underline-offset-2 hover:text-ink">
        Source on GitHub
      </a>
      <span aria-hidden="true" className="text-faint">/</span>
      <Link href="/docs/install/" className="underline underline-offset-2 hover:text-ink">
        Install with Homebrew
      </Link>
    </p>
  );
}

// ---------------------------------------------------------------------------------------------
// Your models, your files
// ---------------------------------------------------------------------------------------------
const modelFacts = [
  'Ask about a PDF, a photo or a screenshot.',
  'Summarise, rewrite, translate, or just talk it through.',
  'Pick another model and ask again. Each one downloads once.',
];

export function ModelsSection() {
  return (
    <section id="models" aria-labelledby="models-title" className="shell mt-24 scroll-mt-24 stipple-top pt-16 md:mt-32 md:pt-20">
      <div className="tone-models grid grid-cols-[minmax(0,1fr)] items-center gap-10 md:grid-cols-[minmax(0,1fr)_minmax(0,1fr)] md:gap-14">
        <Reveal>
          <p className="eyebrow">Models</p>
          <h2 id="models-title" className="headline-mix mt-3 text-balance text-[clamp(2rem,4.4vw,3rem)]">
            Your models, your files. <em>Swap anytime.</em>
          </h2>
          <p className="mt-4 text-muted">
            Open models from Google, Alibaba and others run on your Mac&apos;s own chip. Your chats and files never leave it.
          </p>
          <ul className="mt-5 grid gap-2.5 text-[0.95rem] text-muted">
            {modelFacts.map((f) => (
              <li key={f} className="flex gap-2.5">
                <span aria-hidden="true" className="mt-[0.5em] size-2 shrink-0 rounded-full bg-[var(--p)]" />
                {f}
              </li>
            ))}
          </ul>
          <p className="mt-5 text-sm">
            <Link href="/models/" className="font-medium text-[var(--p-ink)] hover:underline">
              Explore Models <span aria-hidden="true">→</span>
            </Link>
          </p>
        </Reveal>
        <Reveal delay={0.05}>
          <ChatDemo />
        </Reveal>
      </div>
    </section>
  );
}

// ---------------------------------------------------------------------------------------------
// Featured models, straight from the fit page's list.
// ---------------------------------------------------------------------------------------------
const featuredIds = ['gemma4-e4b', 'qwen3.5-4b', 'flux2-klein-4b'];
const featured = featuredIds.map((id) => models.find((m) => m.id === id)!);

export function FeaturedModels() {
  return (
    <section aria-labelledby="featured-title" className="shell tone-models mt-20 md:mt-24">
      <Reveal className="flex flex-wrap items-end justify-between gap-3">
        <h2 id="featured-title" className="display text-[clamp(1.6rem,3vw,2.15rem)]">Good first models</h2>
        <Link href="/models/fit/" className="text-sm font-medium text-[var(--p-ink)] hover:underline">
          See what fits your Mac <span aria-hidden="true">→</span>
        </Link>
      </Reveal>
      <ul className="mt-6 grid grid-cols-[minmax(0,1fr)] gap-4 md:grid-cols-3">
        {featured.map((m, i) => (
          <Reveal key={m.id} delay={i * 0.04}>
            <li className="h-full min-w-0 rounded-card border border-line bg-raised p-5">
              <h3 className="text-lg font-semibold">{m.name}</h3>
              <p className="mt-1.5 text-[0.95rem] text-muted">{m.use}</p>
              <p className="mt-4 text-xs text-faint tabular-nums">{m.downloadGB} GB download · {m.tags.includes('images') ? 'Makes images' : 'Chat'}</p>
            </li>
          </Reveal>
        ))}
      </ul>
    </section>
  );
}

// ---------------------------------------------------------------------------------------------
// Six plain benefits
// ---------------------------------------------------------------------------------------------
const benefits = [
  { title: 'Works offline', text: 'Once a model is on your Mac, it answers with Wi-Fi off.' },
  { title: 'Reads your files', text: 'Drop in a PDF, a receipt photo or a screenshot and ask about it.' },
  { title: 'No account', text: 'No sign-up and no email. Open the app and start.' },
  { title: 'Nothing leaves your Mac', text: 'Chats and files stay here. The app sends no telemetry.' },
  { title: 'Fits your Mac', text: 'Each model says if it runs well on your memory before you download it.' },
  { title: 'Free and open', text: 'Apache-2.0. No trial, no paid tier, and the code is public.' },
];

export function Benefits() {
  return (
    <section aria-labelledby="benefits-title" className="shell mt-24 stipple-top pt-16 md:mt-32 md:pt-20">
      <Heading id="benefits-title" eyebrow="Why Noodle" title={<>Private by <em>default.</em></>} />
      <ul className="mt-10 grid grid-cols-[minmax(0,1fr)] gap-x-8 gap-y-6 sm:grid-cols-2 md:grid-cols-3">
        {benefits.map((b, i) => (
          <Reveal key={b.title} delay={i * 0.03}>
            <li>
              <h3 className="font-semibold">{b.title}</h3>
              <p className="mt-1 text-[0.95rem] text-muted">{b.text}</p>
            </li>
          </Reveal>
        ))}
      </ul>
    </section>
  );
}

// ---------------------------------------------------------------------------------------------
// For developers: containers, runners and the numbers, in one compact band.
// ---------------------------------------------------------------------------------------------
const devLinks = [
  { id: 'containers', title: 'Containers', text: 'Your docker, Compose and Buildx commands in one small Linux VM that sleeps when idle.', href: '/containers/' },
  { id: 'models', title: 'Ask your database', text: 'Connect Postgres, MySQL or MongoDB, ask in plain words and see what each number counted. Uses your Anthropic key.', href: '/data/' },
  { id: 'runners', title: 'CI runners', text: 'GitHub Actions jobs run on your Mac, each in a fresh runner removed when it ends.', href: '/runners/' },
  { id: 'containers', title: 'Benchmarks', text: 'Every number with raw data, the slow results too.', href: '/benchmarks/resources/' },
] as const;

export function DevelopersBand() {
  return (
    <section aria-labelledby="dev-title" className="shell mt-24 md:mt-32">
      <Reveal className="rounded-card border border-line bg-surface p-6 md:p-8">
        <p className="eyebrow">For developers</p>
        <h2 id="dev-title" className="display mt-2 text-[clamp(1.4rem,2.6vw,1.8rem)]">Containers and CI runners live in the same app.</h2>
        <ul className="mt-6 grid grid-cols-[minmax(0,1fr)] gap-3 md:grid-cols-2">
          {devLinks.map((d) => (
            <li key={d.href} className={`tone-${d.id} min-w-0`}>
              <Link href={d.href} className="spring hover-lift block h-full rounded-panel border border-line bg-raised p-4">
                <span className="font-semibold text-[var(--p-ink)]">
                  {d.title} <span aria-hidden="true">→</span>
                </span>
                <span className="mt-1.5 block text-sm text-muted">{d.text}</span>
              </Link>
            </li>
          ))}
        </ul>
        <Command command="brew install --cask ansumanshah/tap/noodle" className="mt-5 w-full max-w-[27rem]" />
        <p className="mt-3 text-xs text-muted">
          Only macOS 27 has been tested so far.{' '}
          <Link href="/docs/security/#untested" className={link}>
            Known limits
          </Link>
        </p>
      </Reveal>
    </section>
  );
}

// ---------------------------------------------------------------------------------------------
// Closing CTA
// ---------------------------------------------------------------------------------------------
export function ClosingCta() {
  return (
    <section aria-labelledby="cta-title" className="shell mt-20 text-center md:mt-28">
      <Reveal className="rounded-card border border-line bg-raised px-6 py-14 md:py-20">
        <h2 id="cta-title" className="headline-mix mx-auto max-w-[18ch] text-[clamp(2.1rem,5vw,3.4rem)]">
          Download it and <em>ask something.</em>
        </h2>
        <p className="mx-auto mt-4 max-w-[48ch] text-muted">Free, no account. Your chats and files stay on this Mac.</p>
        <div className="mt-8 flex flex-col items-center gap-2">
          <DownloadButton />
          <p className="text-xs text-muted">Apple silicon · macOS 26 · Free and open source</p>
          <SecondaryLinks className="mt-1 justify-center" />
        </div>
      </Reveal>
    </section>
  );
}
