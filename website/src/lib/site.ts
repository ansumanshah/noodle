// One place for facts the pages share. Change here, not in components.

export interface Product {
  id: 'containers' | 'data' | 'models' | 'runners';
  name: string;
  tagline: string;
  href: string;
  links: { label: string; href: string }[];
}

export type SectionId = Product['id'];

export const siteConfig = {
  description: 'Run containers, explore databases in read-only mode, chat with local models and host GitHub Actions jobs in one open-source Mac app.',
  name: 'Noodle',
  origin: process.env.NEXT_PUBLIC_SITE_URL ?? 'https://getnoodle.dev',
  author: 'Ansuman Shah',
  /** GitHub "owner/repo". */
  repo: 'ansumanshah/noodle',
  /** The current release. The DMG is attached to the GitHub release of the same tag. */
  release: {
    version: '26.12.11',
    /** Feed metadata only (releases.xml); never rendered. */
    date: '2026-12-28',
    url: 'https://github.com/ansumanshah/noodle/releases/download/v26.12.11/Noodle-26.12.11.dmg',
    notes: 'https://github.com/ansumanshah/noodle/releases/tag/v26.12.11',
  },
};

export const products: Product[] = [
  {
    id: 'containers',
    name: 'Noodle Containers',
    tagline: 'Run containers and Compose projects on an Apple silicon Mac.',
    href: '/docs/containers/',
    links: [
      { label: 'Quickstart', href: '/docs/containers/quickstart/' },
      { label: 'Containers and Compose', href: '/docs/containers/' },
      { label: 'Images and builds', href: '/docs/containers/images/' },
    ],
  },
  {
    id: 'data',
    name: 'Noodle Databases',
    tagline: 'Read-only SQL, CSV export and on-device calculations on Mac.',
    href: '/docs/models/data/',
    links: [
      { label: 'Connect a database', href: '/docs/models/data/#connect' },
      { label: 'On-device calculations', href: '/docs/models/data/#on-this-mac' },
      { label: 'Import connections', href: '/docs/models/data/#import-a-connection' },
      { label: 'What goes to Claude', href: '/docs/models/data/#what-claude-is-told' },
    ],
  },
  {
    id: 'models',
    name: 'Noodle Models',
    tagline: 'Compare local MLX and GGUF models on Apple silicon.',
    href: '/docs/models/',
    links: [
      { label: 'Quickstart', href: '/docs/models/quickstart/' },
      { label: 'Compare models', href: '/docs/models/compare/' },
      { label: 'Catalog and import', href: '/docs/models/catalog/' },
      { label: 'Local API', href: '/docs/models/api/' },
    ],
  },
  {
    id: 'runners',
    name: 'Noodle Runners',
    tagline: 'GitHub Actions jobs on your own Mac, Linux and macOS. A fresh runner per job.',
    href: '/docs/runners/',
    links: [
      { label: 'Quickstart', href: '/docs/runners/quickstart/' },
      { label: 'Labels', href: '/docs/runners/labels/' },
      { label: 'macOS jobs', href: '/docs/runners/macos/' },
    ],
  },
];

export const sections = products.map(({ id, name }) => ({ id, label: name.replace('Noodle ', ''), href: `/${id}/` }));

export const product = (id: Product['id']) => products.find((p) => p.id === id)!;

export const commonPaths = [
  { label: 'Get Noodle on your Mac', href: '/docs/install/' },
  { label: 'Run your first container', href: '/docs/containers/quickstart/' },
  { label: 'Connect a database', href: '/docs/models/data/' },
  { label: 'Chat with a model on your Mac', href: '/docs/models/quickstart/' },
  { label: 'Run GitHub Actions jobs on your Mac', href: '/docs/runners/quickstart/' },
  { label: 'Move over from Docker Desktop or OrbStack', href: '/docs/containers/migrating/' },
  { label: 'Let your AI tools use Noodle', href: '/docs/agents/' },
  { label: 'Something is not working', href: '/docs/troubleshooting/' },
  { label: 'Every command, in one list', href: '/docs/cli/' },
];
