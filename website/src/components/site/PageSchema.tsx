import { pageGraph, type PageFacts } from '@/lib/schema';

/** The page's schema.org data. Put one on every page. */
export function PageSchema(facts: PageFacts) {
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(pageGraph(facts)).replace(/</g, '\\u003c') }} />;
}
