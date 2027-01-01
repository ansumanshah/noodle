import Link from 'next/link';
import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { GithubButton } from '@/components/landing/Hero';
import { DownloadButton } from '@/components/site/DownloadButton';
import { getMDXComponents } from '@/components/mdx';
import { blogSource, formatDate } from '@/lib/source';
import { siteConfig } from '@/lib/site';
import { PageSchema } from '@/components/site/PageSchema';

export const dynamicParams = false;

export function generateStaticParams() {
  return blogSource.getPages().map((p) => ({ slug: p.slugs[0] }));
}

export async function generateMetadata({ params }: PageProps<'/blog/[slug]'>): Promise<Metadata> {
  const p = blogSource.getPage([(await params).slug]);
  if (!p) return {};
  return {
    title: p.data.title,
    description: p.data.description,
    alternates: { canonical: `${p.url}/` },
    openGraph: { type: 'article', publishedTime: p.data.date, url: `${p.url}/`, images: ['/opengraph-image'] },
  };
}

export default async function Post({ params }: PageProps<'/blog/[slug]'>) {
  const p = blogSource.getPage([(await params).slug]);
  if (!p) notFound();
  const MDX = p.data.body;

  return (
    <article className="shell max-w-3xl py-14 md:py-20">
      <PageSchema
        path={`${p.url}/`}
        name={p.data.title}
        description={p.data.description ?? ''}
        type="BlogPosting"
        parents={[{ name: 'Blog', path: '/blog/' }]}
        extra={{ datePublished: p.data.date, image: new URL('/opengraph-image', siteConfig.origin).href }}
      />
      <header>
        <Link href="/blog/" className="eyebrow hover:underline">Blog</Link>
        <h1 className="display mt-4 text-balance text-[clamp(2rem,4.6vw,3rem)]">{p.data.title}</h1>
        <p className="mt-4 text-[1.08rem] text-muted">{p.data.description}</p>
        <p className="mt-4 text-sm text-faint">
          {siteConfig.author} · <time dateTime={p.data.date}>{formatDate(p.data.date)}</time>
        </p>
      </header>
      <div className="prose mt-10 max-w-none">
        <MDX components={getMDXComponents()} />
      </div>
      <aside className="panel-tint mt-16 rounded-card px-6 py-10 text-center">
        <h2 className="display text-[clamp(1.6rem,3.6vw,2.2rem)]">Try it on your Mac</h2>
        <p className="mx-auto mt-3 max-w-[46ch] text-muted">Noodle is free and open source. If it saves you time, a star on GitHub helps other people find it.</p>
        <div className="mt-6 flex flex-wrap items-center justify-center gap-3">
          <DownloadButton />
          <GithubButton />
        </div>
      </aside>
    </article>
  );
}
