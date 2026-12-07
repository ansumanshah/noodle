// Tell Bing, Yandex, Seznam and Naver about new or changed pages through IndexNow.
// Google does not read IndexNow; it uses the sitemap and Search Console.
// Run after a deploy:
//   node scripts/indexnow.mjs /models/fit/ /compare/   submit these paths
//   node scripts/indexnow.mjs                          submit every URL in out/sitemap.xml (or the live one)
//   add --dry-run to print the list without sending it
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';

const HOST = 'getnoodle.dev';
const KEY = 'b17a00a09e624e6a65040c2e0441375a'; // served from public/<KEY>.txt
const args = process.argv.slice(2);
const dryRun = args.includes('--dry-run');
const paths = args.filter((a) => !a.startsWith('--'));

const locs = (xml) => [...xml.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1].trim());
let urls;
if (paths.length) {
  urls = paths.map((p) => new URL(p, `https://${HOST}`).href);
} else {
  const local = path.resolve(import.meta.dirname, '..', 'out', 'sitemap.xml');
  if (existsSync(local)) urls = locs(readFileSync(local, 'utf8'));
  else {
    const res = await fetch(`https://${HOST}/sitemap.xml`);
    if (!res.ok) throw new Error(`sitemap fetch -> ${res.status}`);
    urls = locs(await res.text());
  }
}
urls = [...new Set(urls)].filter((u) => new URL(u).host === HOST);
if (!urls.length) throw new Error('no URLs to submit');

console.log(`${urls.length} URL(s):\n${urls.join('\n')}`);
if (dryRun) process.exit(0);

// IndexNow takes up to 10,000 URLs per request; this site has far fewer.
const res = await fetch('https://api.indexnow.org/indexnow', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json; charset=utf-8' },
  body: JSON.stringify({ host: HOST, key: KEY, keyLocation: `https://${HOST}/${KEY}.txt`, urlList: urls }),
});
console.log(`IndexNow: HTTP ${res.status}`);
if (!res.ok && res.status !== 202) process.exit(1);
