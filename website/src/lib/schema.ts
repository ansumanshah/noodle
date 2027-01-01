import type { FaqItem } from './faq';
import { products, siteConfig } from './site';

// schema.org data. Noodle, its site and its publisher are each described once here, with an @id other nodes refer to.

export type Node = Record<string, unknown>;

const at = (path: string) => new URL(path, siteConfig.origin).href;
const ids = { app: at('/#app'), site: at('/#website'), publisher: at('/#publisher') };
const repo = `https://github.com/${siteConfig.repo}`;

const publisher: Node = {
  '@type': 'Organization',
  '@id': ids.publisher,
  name: siteConfig.name,
  url: at('/'),
  logo: { '@type': 'ImageObject', url: at('/brand/icon/noodle-app-icon-256.png'), width: 256, height: 256 },
  founder: { '@type': 'Person', name: siteConfig.author },
  sameAs: [repo],
};

const website: Node = {
  '@type': 'WebSite',
  '@id': ids.site,
  name: siteConfig.name,
  url: at('/'),
  description: siteConfig.description,
  inLanguage: 'en',
  publisher: { '@id': ids.publisher },
};

const app: Node = {
  '@type': 'SoftwareApplication',
  '@id': ids.app,
  name: siteConfig.name,
  description: siteConfig.description,
  url: at('/'),
  applicationCategory: 'DeveloperApplication',
  operatingSystem: 'macOS 26 or later',
  processorRequirements: 'Apple silicon',
  softwareVersion: siteConfig.release.version,
  releaseNotes: siteConfig.release.notes,
  downloadUrl: siteConfig.release.url,
  installUrl: at('/docs/install/'),
  softwareHelp: { '@type': 'CreativeWork', url: at('/docs/') },
  license: 'https://www.apache.org/licenses/LICENSE-2.0',
  isAccessibleForFree: true,
  offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
  featureList: products.map((p) => p.tagline),
  screenshot: at('/media/containers-light.webp'),
  author: { '@type': 'Person', name: siteConfig.author },
  publisher: { '@id': ids.publisher },
  sameAs: [repo],
};

export interface Crumb {
  name: string;
  path: string;
}

export interface PageFacts {
  /** With slashes at both ends. */
  path: string;
  name: string;
  description: string;
  /** WebPage, or a narrower type such as TechArticle. */
  type?: string;
  /** Pages between Home and this one. */
  parents?: Crumb[];
  /** Links this page lists, for index pages. */
  items?: Crumb[];
  /** False on pages that are not about Noodle alone. */
  aboutNoodle?: boolean;
  faq?: FaqItem[] | { q: string; a: string }[];
  /** Extra properties for the page node, such as datePublished. */
  extra?: Node;
}

const isArticle = (type: string) => type.endsWith('Article') || type === 'BlogPosting';

export function pageGraph({ path, name, description, type = 'WebPage', parents = [], items, aboutNoodle = true, faq, extra }: PageFacts): Node {
  const url = at(path);
  const trail = [{ name: 'Home', path: '/' }, ...parents, { name, path }];
  const page: Node = {
    '@type': type,
    '@id': `${url}#page`,
    url,
    [isArticle(type) ? 'headline' : 'name']: name,
    description,
    inLanguage: 'en',
    isPartOf: { '@id': ids.site },
    ...(aboutNoodle ? { about: { '@id': ids.app } } : {}),
    publisher: { '@id': ids.publisher },
    ...(isArticle(type) ? { mainEntityOfPage: url, author: { '@type': 'Person', name: siteConfig.author }, isAccessibleForFree: true } : {}),
    ...(items ? { mainEntity: { '@type': 'ItemList', itemListElement: items.map((item, i) => ({ '@type': 'ListItem', position: i + 1, name: item.name, url: at(item.path) })) } } : {}),
    ...extra,
  };
  const graph: Node[] = [publisher, website, app, page];
  if (path !== '/') {
    // schema.org defines `breadcrumb` on WebPage only.
    if (!isArticle(type)) page.breadcrumb = { '@id': `${url}#breadcrumb` };
    graph.push({
      '@type': 'BreadcrumbList',
      '@id': `${url}#breadcrumb`,
      itemListElement: trail.map((crumb, i) => ({ '@type': 'ListItem', position: i + 1, name: crumb.name, item: at(crumb.path) })),
    });
  }
  if (faq?.length) {
    graph.push({
      '@type': 'FAQPage',
      '@id': `${url}#faq`,
      isPartOf: { '@id': ids.site },
      mainEntity: faq.map((item) => ({ '@type': 'Question', name: item.q, acceptedAnswer: { '@type': 'Answer', text: item.a } })),
    });
  }
  return { '@context': 'https://schema.org', '@graph': graph };
}
