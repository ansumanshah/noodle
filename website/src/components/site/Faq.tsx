import Link from 'next/link';
import type { FaqItem } from '@/lib/faq';

interface FaqProps {
  items: FaqItem[];
  className?: string;
}

// Questions as <details>, the same pattern the product pages use.
export function Faq({ items, className = '' }: FaqProps) {
  return (
    <section aria-labelledby="faq-title" className={`shell max-w-3xl ${className}`}>
      <h2 id="faq-title" className="display text-[clamp(1.8rem,4vw,2.6rem)]">Questions</h2>
      <div className="mt-6 divide-y divide-[var(--line)] border-y border-line">
        {items.map((f) => (
          <details key={f.q} className="faq group py-4">
            <summary className="flex cursor-pointer list-none items-center justify-between gap-4 font-medium">
              {f.q}
              <span aria-hidden="true" className="faq-plus text-xl text-faint">+</span>
            </summary>
            <p className="faq-body mt-2 text-muted">
              {f.a}
              {f.link ? (
                <>
                  {' '}
                  <Link href={f.link.href} className="font-medium text-[var(--accent-ink)] hover:underline">
                    {f.link.label} <span aria-hidden="true">→</span>
                  </Link>
                </>
              ) : null}
            </p>
          </details>
        ))}
      </div>
    </section>
  );
}
