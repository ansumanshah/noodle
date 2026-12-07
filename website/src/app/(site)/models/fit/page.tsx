import type { Metadata } from 'next';
import { Suspense } from 'react';
import { FitPicker } from '@/components/product/FitPicker';

export const metadata: Metadata = {
  title: 'Which model fits your Mac',
  description: 'Pick your Mac and its memory. See which local models run well, which are a tight fit, and the command to get each one.',
  alternates: { canonical: '/models/fit/' },
};

export default function Page() {
  return (
    <div className="tone-models">
      <div className="wash py-14 md:py-20">
        <header className="shell text-center">
          <h1 className="display mx-auto max-w-[18ch] text-balance text-[clamp(2.4rem,6vw,4.2rem)]">Which model fits your Mac?</h1>
          <p className="mx-auto mt-5 max-w-[48ch] text-[1.08rem] leading-relaxed text-muted">Pick your chip and memory. We show what runs well.</p>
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
