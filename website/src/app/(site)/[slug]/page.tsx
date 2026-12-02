import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { ComparePageView } from '@/components/product/ComparePageView';
import { comparePage, comparePages } from '@/lib/compare-pages';

export const dynamicParams = false;

export function generateStaticParams() {
  return comparePages.map((p) => ({ slug: p.slug }));
}

export async function generateMetadata({ params }: PageProps<'/[slug]'>): Promise<Metadata> {
  const p = comparePage((await params).slug);
  if (!p) return {};
  return { title: p.title, description: p.description, alternates: { canonical: `/${p.slug}/` } };
}

export default async function Page({ params }: PageProps<'/[slug]'>) {
  const p = comparePage((await params).slug);
  if (!p) notFound();
  return <ComparePageView page={p} />;
}
