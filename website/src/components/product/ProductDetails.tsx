import Link from 'next/link';

export function ProductDetails({ id }: { id: 'models' | 'data' }) {
  return (
    <nav aria-label="Benchmarks and guides" className="mt-4 flex flex-wrap justify-center gap-x-6 gap-y-2 text-sm font-medium text-[var(--p-ink)]">
      <a className="hover:underline" href={id === 'models' ? '#models' : '#sqlite'}>Mac mini M4 results ↓</a>
      {id === 'models'
        ? <Link className="hover:underline" href="/docs/models/compare/">Compare models →</Link>
        : <Link className="hover:underline" href="/docs/models/data/#on-this-mac">On-device chat →</Link>}
    </nav>
  );
}
