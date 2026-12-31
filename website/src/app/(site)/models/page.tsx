import type { Metadata } from 'next';
import Link from 'next/link';
import { ConnectSnippets } from '@/components/landing/ConnectSnippets';
import { ProductPage } from '@/components/product/ProductPage';
import { pages } from '@/lib/product-pages';

export const metadata: Metadata = {
  title: 'Compare local MLX and GGUF models on Mac',
  description: pages.models.lede,
  alternates: { canonical: '/models/' },
  openGraph: { url: '/models/' },
};

export default function Page() {
  return (
    <>
      <ProductPage id="models" />
      <section aria-labelledby="connect-title" className="shell tone-models mt-20 max-w-3xl md:mt-28">
        <h2 id="connect-title" className="display text-[clamp(1.8rem,4vw,2.6rem)]">Use it from your own tools</h2>
        <p className="mt-3 text-muted">
          OpenAI and Anthropic clients talk to <code className="rounded bg-surface px-1.5 py-0.5 font-mono text-[0.86em] text-ink">http://models.noodle.local/v1</code>.{' '}
          <Link href="/docs/models/api/" className="font-medium text-[var(--p-ink)] hover:underline">Local API reference →</Link>
        </p>
        <ConnectSnippets />
      </section>
      <p className="shell mt-16 text-center">
        <Link href="/models/fit/" className="font-semibold text-[var(--models-ink)] hover:underline">Which model fits your Mac? →</Link>
      </p>
    </>
  );
}
