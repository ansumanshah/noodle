export interface FaqItem {
  q: string;
  a: string;
  link?: { href: string; label: string };
}

export const plainFaq: FaqItem[] = [
  {
    q: 'Which Macs can run Noodle?',
    a: 'Noodle requires Apple silicon and macOS 26 or later. Local models need extra memory and disk space. You can skip them during setup.',
    link: { href: '/models/fit/', label: 'Find a model for your Mac' },
  },
  {
    q: 'Can I keep my current Docker setup?',
    a: 'Yes. Run noodle setup --no-use to add Noodle without changing your default context. Use docker --context noodle ps to list just its containers.',
    link: { href: '/docs/install/', label: 'What setup changes' },
  },
  {
    q: 'What works offline?',
    a: 'You can chat with a downloaded local model, read a SQLite file or run an image you already have. Image pulls, hosted databases, GitHub jobs and cloud AI services need a connection.',
  },
  {
    q: 'What leaves my Mac?',
    a: 'Local chat can run offline. Queries go to the database you connect to. Asking Claude can send your question, schema details and sample values to Anthropic. Cloud coding tasks contact the provider you choose.',
    link: { href: '/docs/models/data/#what-claude-is-told', label: 'Preview a database request' },
  },
  {
    q: 'What does it cost?',
    a: 'Noodle is free under Apache-2.0. There is no Noodle account. External services such as Anthropic use your own account and may charge you.',
    link: { href: '/licenses/', label: 'Licences and source' },
  },
  {
    q: 'Can I use it on a company Mac?',
    a: 'Check your company’s rules for local virtual machines, model downloads, data sharing and self-hosted runners. Noodle supports managed restrictions. Review the security limits before connecting work data.',
    link: { href: '/docs/security/', label: 'Security and known limits' },
  },
];
