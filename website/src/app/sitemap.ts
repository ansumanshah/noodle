import type { MetadataRoute } from 'next';
import { comparePages } from '@/lib/compare-pages';
import { allSkills } from '@/lib/skills';
import { blogSource, source } from '@/lib/source';
import { siteConfig } from '@/lib/site';

export const dynamic = 'force-static';

const SITE_UPDATED = new Date('2026-12-27');
const MODELS_AND_DATA_UPDATED = new Date('2026-12-31');

export default function sitemap(): MetadataRoute.Sitemap {
  const at = (path: string) => new URL(path.endsWith('/') ? path : `${path}/`, siteConfig.origin).href;
  const fixed = ['/', '/models/', '/models/fit/', '/containers/', '/data/', '/runners/', '/docs/', '/benchmarks/resources/', '/releases/', '/licenses/', '/compare/', '/apps/', '/skills/', ...comparePages.map((p) => `/${p.slug}/`), ...allSkills.map((s) => `/skills/${s.slug}/`), '/blog/'];
  return [
    ...fixed.map((path) => ({ url: at(path), lastModified: ['/', '/models/', '/models/fit/', '/data/', '/docs/'].includes(path) ? MODELS_AND_DATA_UPDATED : SITE_UPDATED })),
    { url: at('/benchmarks/mac-mini-m4-16gb/'), lastModified: MODELS_AND_DATA_UPDATED },
    ...source.getPages().map((p) => ({
      url: at(p.url),
      lastModified: /^\/docs\/(benchmarks|models(\/(compare|data))?)\/?$/.test(p.url) ? MODELS_AND_DATA_UPDATED : SITE_UPDATED,
    })),
    ...blogSource.getPages().map((p) => ({
      url: at(p.url),
      lastModified: p.data.date ? new Date(p.data.date) : SITE_UPDATED,
    })),
  ];
}
