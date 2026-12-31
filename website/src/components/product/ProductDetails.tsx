import Link from 'next/link';
import { siteConfig } from '@/lib/site';

export function ProductDetails({ id, title, description }: { id: 'models' | 'data'; title: string; description: string }) {
  const url = new URL('/' + id + '/', siteConfig.origin).href;
  const image = new URL('/media/' + id + '-light.webp', siteConfig.origin).href;
  const page = {
    '@context': 'https://schema.org',
    '@type': 'WebPage',
    name: title,
    description,
    url,
    primaryImageOfPage: { '@type': 'ImageObject', contentUrl: image },
    about: { '@type': 'SoftwareApplication', name: siteConfig.name, url: siteConfig.origin,
      applicationCategory: 'DeveloperApplication', operatingSystem: 'macOS 26 or later, Apple silicon',
      offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' } },
  };
  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(page).replace(/</g, '\\u003c') }} />
      {siteConfig.release.version === '26.12.11' && (
        <p className="mx-auto mt-4 max-w-[60ch] text-sm text-muted">
          <strong className="text-ink">Next beta preview</strong> · {id === 'models'
            ? 'For You, Compare and Auto Optimize'
            : 'Table search, CSV export and on-device chat'} are coming after 26.12.11. Screens show sample data.
        </p>
      )}
      <nav aria-label="Benchmarks and guides" className="mt-4 flex flex-wrap justify-center gap-x-6 gap-y-2 text-sm font-medium text-[var(--p-ink)]">
        <a className="hover:underline" href={id === 'models' ? '#models' : '#sqlite'}>Mac mini M4 results ↓</a>
        {id === 'models'
          ? <Link className="hover:underline" href="/docs/models/compare/">Compare models →</Link>
          : <Link className="hover:underline" href="/docs/models/data/#on-this-mac">On-device chat →</Link>}
      </nav>
    </>
  );
}
