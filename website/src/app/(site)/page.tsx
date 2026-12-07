import type { Metadata } from 'next';
import { Faq } from '@/components/site/Faq';
import { plainFaq } from '@/lib/faq';
import { siteConfig } from '@/lib/site';
import { Hero } from '@/components/landing/Hero';
import {
  Benefits,
  ClosingCta,
  DevelopersBand,
  FeaturedModels,
  ModelsSection,
} from '@/components/landing/Sections';

export const metadata: Metadata = {
  title: { absolute: 'Noodle: private AI on your Mac, offline and free' },
  alternates: { canonical: '/' },
};

const jsonLd = {
  '@context': 'https://schema.org',
  '@type': 'SoftwareApplication',
  name: 'Noodle',
  description: 'Chat with AI models on your Mac and ask about your files. Works offline, no account. Containers and CI runners for developers. Free and open source.',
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
      <ModelsSection />
      <FeaturedModels />
      <Benefits />
      <DevelopersBand />
      <Faq items={plainFaq} className="mt-24 md:mt-32" />
      <ClosingCta />
    </>
  );
}
