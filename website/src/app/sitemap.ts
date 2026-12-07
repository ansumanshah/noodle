import type { MetadataRoute } from 'next';
import { comparePages } from '@/lib/compare-pages';
import { blogSource, source } from '@/lib/source';
import { siteConfig } from '@/lib/site';

export const dynamic = 'force-static';

export default function sitemap(): MetadataRoute.Sitemap {
  const at = (path: string) => new URL(path.endsWith('/') ? path : `${path}/`, siteConfig.origin).href;
  const fixed = ['/', '/models/', '/models/fit/', '/containers/', '/runners/', '/docs/', '/benchmarks/resources/', '/releases/', '/licenses/', '/compare/', ...comparePages.map((p) => `/${p.slug}/`), '/blog/'];
  return [...fixed, ...source.getPages().map((p) => p.url), ...blogSource.getPages().map((p) => p.url)].map((path) => ({ url: at(path) }));
}
