import { blogPosts } from '@/lib/source';
import { siteConfig } from '@/lib/site';

export const dynamic = 'force-static';

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

export function GET() {
  const at = (path: string) => new URL(path, siteConfig.origin).href;
  const items = blogPosts()
    .map(
      (p) => `    <item>
      <title>${esc(p.data.title)}</title>
      <link>${at(`${p.url}/`)}</link>
      <guid>${at(`${p.url}/`)}</guid>
      <pubDate>${new Date(`${p.data.date}T00:00:00Z`).toUTCString()}</pubDate>
      <description>${esc(p.data.description ?? '')}</description>
    </item>`,
    )
    .join('\n');
  const body = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>Noodle blog</title>
    <link>${at('/blog/')}</link>
    <description>Containers, local AI models and CI on Apple silicon Macs.</description>
    <atom:link href="${at('/blog.xml')}" rel="self" type="application/rss+xml" />
${items}
  </channel>
</rss>`;
  return new Response(body, { headers: { 'Content-Type': 'application/rss+xml; charset=utf-8' } });
}
