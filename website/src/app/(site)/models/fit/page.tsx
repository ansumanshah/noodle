import type { Metadata } from 'next';
import { Suspense } from 'react';
import Link from 'next/link';
import { FitPicker } from '@/components/product/FitPicker';
import { PageSchema } from '@/components/site/PageSchema';

export const metadata: Metadata = {
  title: 'Which model fits your Mac',
  description: 'Pick your Mac and its memory. See which local models run well, which are a tight fit, and the command to get each one.',
  alternates: { canonical: '/models/fit/' },
};

export default function Page() {
  return (
    <div className="tone-models">
      <PageSchema path="/models/fit/" name="Which model fits your Mac" description={metadata.description!} parents={[{ name: 'Models', path: '/models/' }]} />
      <div className="wash py-14 md:py-20">
        <header className="shell text-center">
          <h1 className="display mx-auto max-w-[18ch] text-balance text-[clamp(2.4rem,6vw,4.2rem)]">Which model fits your Mac?</h1>
          <p className="mx-auto mt-5 max-w-[48ch] text-[1.08rem] leading-relaxed text-muted">Pick your chip and memory for a fit estimate. Speed and coding accuracy depend on the model and runtime.</p>
          <Link href="/benchmarks/mac-mini-m4-16gb/" className="mt-4 inline-block font-medium text-[var(--p-ink)] hover:underline">See measured results on a 16 GB M4 Mac mini →</Link>
        </header>
      </div>
      <div className="shell mt-8 pb-24">
        <Suspense fallback={<div className="h-96" />}>
          <FitPicker />
        </Suspense>
      </div>
    </div>
  );
}
