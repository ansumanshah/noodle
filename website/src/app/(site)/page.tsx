import type { Metadata } from 'next';
import { siteConfig } from '@/lib/site';
import { Hero } from '@/components/landing/Hero';
import {
  BeforeYouInstall,
  ClosingCta,
  ContainersSection,
  ModelsSection,
  RunnersSection,
} from '@/components/landing/Sections';

export const metadata: Metadata = {
  title: { absolute: 'Noodle: local AI, containers and CI runners on your Mac' },
  alternates: { canonical: '/' },
};

const jsonLd = {
  '@context': 'https://schema.org',
  '@type': 'SoftwareApplication',
  name: 'Noodle',
  description: 'Local AI, Docker and CI runners in one small Mac app. Free, open source, no account.',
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
      <ContainersSection />
      <RunnersSection />
      <BeforeYouInstall />
      <ClosingCta />
    </>
  );
}
