import Link from 'next/link';
import { footerLinks } from '@/components/apps/apps';
import { Mark } from '@/components/ui/Mark';
import { sections, siteConfig } from '@/lib/site';

const cols = [
  { title: 'Products', items: sections },
  {
    title: 'Docs',
    items: [
      { label: 'Install', href: '/docs/install/' },
      { label: 'CLI', href: '/docs/cli/' },
      { label: 'Scripts and AI tools', href: '/docs/agents/' },
      { label: 'llms.txt', href: '/llms.txt' },
      { label: 'Security', href: '/docs/security/' },
    ],
  },
  { title: 'Guides', items: [{ label: 'Which model fits your Mac', href: '/models/fit/' }, { label: 'Agent skills', href: '/skills/' }, { label: 'Compare', href: '/compare/' }] },
  {
    title: 'Project',
    items: [
      { label: 'Container benchmarks', href: '/benchmarks/resources/' },
      { label: 'M4 models and SQLite', href: '/benchmarks/mac-mini-m4-16gb/' },
      { label: 'Blog', href: '/blog/' },
      { label: 'Releases', href: '/releases/' },
      { label: 'RSS', href: '/releases.xml' },
      { label: 'Licences and kernel source', href: '/licenses/' },
    ],
  },
  { title: 'More apps', items: footerLinks('noodle') },
];

export function Footer() {
  return (
    <footer className="mt-24 overflow-hidden border-t border-line">
      <div className="shell grid gap-10 py-12 sm:grid-cols-2 lg:grid-cols-[1.3fr_repeat(5,1fr)]">
        <div>
          <Link href="/" className="flex items-center gap-2 font-semibold">
            <Mark size={32} />
            {siteConfig.name}
          </Link>
          <p className="mt-3 max-w-[32ch] text-sm text-muted">Made by {siteConfig.author}. Free and open source under Apache-2.0.</p>
        </div>
        {cols.map((col) => (
          <nav key={col.title} aria-label={col.title}>
            <h2 className="eyebrow">{col.title}</h2>
            <ul className="mt-4 grid gap-2.5 text-sm">
              {col.items.map((item) => (
                <li key={item.href}>
                  <Link href={item.href} className="text-muted hover:text-ink">
                    {item.label}
                  </Link>
                </li>
              ))}
            </ul>
          </nav>
        ))}
      </div>
      <div className="shell grid gap-2 border-t border-line py-6 text-xs text-faint">
        <p>Docker is a trademark of Docker, Inc. OrbStack and other product names belong to their owners. Noodle is independent software and is not affiliated with them.</p>
        <p>The guest kernel is Linux under GPL-2.0, with matching sources published with each release.</p>
      </div>
      {/* The name set huge across the bottom and cut off by the page edge. Decorative: the logo link above names it. */}
      <div aria-hidden="true" className="footer-wordmark display">
        noodle
      </div>
    </footer>
  );
}
