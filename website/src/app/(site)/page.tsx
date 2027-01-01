import type { Metadata } from 'next';
import { Faq } from '@/components/site/Faq';
import { plainFaq } from '@/lib/faq';
import { siteConfig } from '@/lib/site';
import { Hero } from '@/components/landing/Hero';
import { FirstSteps, GetNoodle, Measured, TryProject } from '@/components/landing/Sections';
import { PageSchema } from '@/components/site/PageSchema';

export const metadata: Metadata = {
  title: { absolute: 'Noodle for Mac · Containers, databases, local models and runners' },
  alternates: { canonical: '/' },
};

export default function Home() {
  return (
    <>
      <PageSchema path="/" name="Noodle for Mac" description={siteConfig.description} faq={plainFaq} />
      <Hero />
      <FirstSteps />
      <TryProject />
      <Measured />
      <Faq items={plainFaq} className="mt-20 md:mt-24" />
      <GetNoodle />
    </>
  );
}
