import Link from 'next/link';
import type { Metadata } from 'next';
import { blogPosts, formatDate } from '@/lib/source';
import { PageSchema } from '@/components/site/PageSchema';

export const metadata: Metadata = {
  title: 'Blog',
  description: 'Notes on containers, local AI models and CI on Apple silicon Macs, with measured numbers.',
  alternates: { canonical: '/blog/', types: { 'application/rss+xml': '/blog.xml' } },
};

export default function Blog() {
  return (
    <div className="shell max-w-3xl py-14 md:py-20">
      <PageSchema path="/blog/" name="Blog" type="CollectionPage" description={metadata.description!} items={blogPosts().map((p) => ({ name: p.data.title, path: `${p.url}/` }))} />
      <header>
        <p className="eyebrow">Blog</p>
        <h1 className="display mt-4 text-[clamp(2.2rem,5vw,3.4rem)]">Notes from building Noodle</h1>
        <p className="mt-4 text-muted">
          Containers, local models and CI on a Mac, with the numbers behind them.{' '}
          <a href="/blog.xml" className="font-medium text-[var(--accent-ink)] hover:underline">RSS feed</a>
        </p>
      </header>
      <ul className="mt-12 divide-y divide-[var(--line)] border-y border-line">
        {blogPosts().map((p) => (
          <li key={p.url}>
            <Link href={`${p.url}/`} className="group block py-6">
              <time dateTime={p.data.date} className="text-sm text-faint">{formatDate(p.data.date)}</time>
              <h2 className="mt-1 text-xl font-semibold tracking-tight group-hover:underline">{p.data.title}</h2>
              <p className="mt-2 text-muted">{p.data.description}</p>
            </Link>
          </li>
        ))}
      </ul>
    </div>
  );
}
