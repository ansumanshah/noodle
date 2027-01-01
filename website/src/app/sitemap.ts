import type { MetadataRoute } from 'next';
import { comparePages } from '@/lib/compare-pages';
import { allSkills } from '@/lib/skills';
import { blogSource, source } from '@/lib/source';
import { siteConfig } from '@/lib/site';

export const dynamic = 'force-static';

const SITE_UPDATED = new Date('2027-01-01');

export default function sitemap(): MetadataRoute.Sitemap {
  const at = (path: string) => new URL(path.endsWith('/') ? path : `${path}/`, siteConfig.origin).href;
  const fixed = ['/', '/models/', '/models/fit/', '/containers/', '/data/', '/runners/', '/docs/', '/benchmarks/resources/', '/releases/', '/licenses/', '/compare/', '/apps/', '/skills/', ...comparePages.map((p) => `/${p.slug}/`), ...allSkills.map((s) => `/skills/${s.slug}/`), '/blog/'];
  return [
    ...fixed.map((path) => ({ url: at(path), lastModified: SITE_UPDATED })),
    { url: at('/benchmarks/mac-mini-m4-16gb/'), lastModified: SITE_UPDATED },
    ...source.getPages().map((p) => ({
      url: at(p.url),
      lastModified: SITE_UPDATED,
    })),
    ...blogSource.getPages().map((p) => ({
      url: at(p.url),
      lastModified: p.data.date ? new Date(p.data.date) : SITE_UPDATED,
    })),
  ];
}
