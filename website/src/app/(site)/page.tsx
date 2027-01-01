import type { Metadata } from 'next';
import { Faq } from '@/components/site/Faq';
import { plainFaq } from '@/lib/faq';
import { siteConfig } from '@/lib/site';
import { Hero } from '@/components/landing/Hero';
import { FirstSteps, GetNoodle, Measured, TryProject } from '@/components/landing/Sections';

export const metadata: Metadata = {
  title: { absolute: 'Noodle for Mac · Containers, databases, local models and runners' },
  alternates: { canonical: '/' },
};

const jsonLd = {
  '@context': 'https://schema.org',
  '@type': 'SoftwareApplication',
  name: 'Noodle',
  description: siteConfig.description,
  url: siteConfig.origin,
  applicationCategory: 'DeveloperApplication',
  operatingSystem: 'macOS 26 or later, Apple silicon',
  license: 'https://www.apache.org/licenses/LICENSE-2.0',
  offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
  downloadUrl: siteConfig.release.url,
  softwareVersion: siteConfig.release.version,
  sameAs: [`https://github.com/${siteConfig.repo}`],
  author: { '@type': 'Person', name: siteConfig.author },
};

export default function Home() {
  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd).replace(/</g, '\\u003c') }} />
      <Hero />
      <FirstSteps />
      <TryProject />
      <Measured />
      <Faq items={plainFaq} className="mt-20 md:mt-24" />
      <GetNoodle />
    </>
  );
}
