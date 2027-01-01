import Link from 'next/link';
import { DownloadButton } from '@/components/site/DownloadButton';
import { Command } from '@/components/ui/Command';
import { Reveal } from '@/components/ui/Reveal';
import { siteConfig } from '@/lib/site';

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

const guides = [
  {
    id: 'containers', title: 'Start Redis', href: '/docs/containers/quickstart/', link: 'Run your first container',
    text: 'Keep your current Docker context. Run Redis on a free port, check for PONG and remove the demo container.',
  },
  {
    id: 'data', title: 'Explore a database', href: '/data/', link: 'See database tools',
    text: 'Browse tables and run read-only SQL without AI. Save results as CSV, total a table with Apple Intelligence, or review what a question will send to Claude.',
  },
  {
    id: 'models', title: 'Pick a local model', href: '/models/', link: 'Explore local models',
    text: 'Check what fits your Mac, then put two installed models side by side on your own prompt.',
  },
  {
    id: 'runners', title: 'Run a trusted workflow', href: '/docs/runners/security/', link: 'Check runner permissions',
    text: 'Connect a GitHub repository you trust. Linux jobs can reach the Docker socket. By default, enabled macOS jobs run as your Mac user.',
  },
];

export function FirstSteps() {
  return (
    <section aria-labelledby="steps-title" className="shell mt-16 stipple-top pt-14 md:mt-24 md:pt-20">
      <h2 id="steps-title" className="display text-balance text-[clamp(2rem,4.4vw,3rem)]">Where to start</h2>
      <ul className="mt-8 grid gap-x-14 gap-y-10 md:grid-cols-2">
        {guides.map((guide) => (
          <li key={guide.id} id={guide.id} className="scroll-mt-24">
            <h3 className="text-xl font-semibold">{guide.title}</h3>
            <p className="mt-2 max-w-[52ch] text-muted">{guide.text}</p>
            <Link href={guide.href} className="mt-3 inline-flex items-center gap-1 text-sm font-medium text-[var(--accent-ink)] hover:underline">
              {guide.link} <span aria-hidden="true">→</span>
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}

// Noodle's own figures. Speed and wakeups: the six-engine run. Memory: daemon-footprint.json, a separate run.
// Other engines' figures stay on the benchmarks page.
const figures = [
  { value: '14.7 ms', label: 'docker run' },
  { value: '0.34 s', label: 'engine start from cold' },
  { value: '7 MB', label: 'engine memory, VM asleep' },
  { value: '0', label: 'CPU wakeups while idle' },
];

export function Measured() {
  return (
    <section aria-labelledby="measured-title" className="shell mt-20 md:mt-24">
      <h2 id="measured-title" className="display text-balance text-[clamp(2rem,4.4vw,3rem)]">Measured on a Mac mini</h2>
      <dl className="mt-8 grid grid-cols-2 gap-x-6 gap-y-8 md:grid-cols-4">
        {figures.map((figure) => (
          <div key={figure.label} className="flex flex-col-reverse justify-end">
            <dt className="mt-1 text-sm text-muted">{figure.label}</dt>
            <dd className="text-3xl font-semibold tabular-nums">{figure.value}</dd>
          </div>
        ))}
      </dl>
      <Link href="/docs/benchmarks/#engines" className="mt-6 inline-flex items-center gap-1 text-sm font-medium text-[var(--accent-ink)] hover:underline">
        Six engines compared, including where Noodle loses <span aria-hidden="true">→</span>
      </Link>
    </section>
  );
}

export function TryProject() {
  return (
    <section aria-labelledby="try-title" className="shell mt-20 md:mt-24">
      <h2 id="try-title" className="display text-balance text-[clamp(2rem,4.4vw,3rem)]">Try your own project</h2>
      <p className="mt-3 max-w-[60ch] text-muted">
        Keep your project running on your current Docker engine, then run this in its folder. Noodle starts a copy, compares the state of each service and removes the copy. Your containers, volumes and files stay as they are. A service that sends mail or calls other systems does so in the copy too.
      </p>
      <Command command="noodle try" className="mt-6 w-full max-w-[27rem]" />
      <Link href="/docs/containers/migrating/" className="mt-4 inline-flex items-center gap-1 text-sm font-medium text-[var(--accent-ink)] hover:underline">
        Move from another engine <span aria-hidden="true">→</span>
      </Link>
    </section>
  );
}

export function GetNoodle() {
  return (
    <section aria-labelledby="install-title" className="shell mt-20 text-center md:mt-24">
      <Reveal className="stipple-top pt-16">
        <h2 id="install-title" className="display text-[clamp(2rem,4.4vw,3rem)]">Get Noodle</h2>
        <p className="mt-3 text-muted">Free and open source for Apple silicon Macs running macOS 26 or later.</p>
        <div className="mt-6 flex flex-col items-center gap-4">
          <DownloadButton />
          <span className="text-sm text-muted">or use Homebrew</span>
          <Command command="brew install --cask ansumanshah/tap/noodle" className="w-full max-w-[27rem]" />
          <SecondaryLinks className="justify-center" />
        </div>
      </Reveal>
    </section>
  );
}
