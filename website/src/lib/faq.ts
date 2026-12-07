export interface FaqItem {
  q: string;
  a: string;
  link?: { href: string; label: string };
}

// Plain-language questions shown on the home page and on /models. Keep each answer honest and short.
export const plainFaq: FaqItem[] = [
  {
    q: 'Does it work offline?',
    a: 'Yes, once a model is downloaded. Chats, your files and image making all work with Wi-Fi off. You need the internet only to get the app and each model.',
  },
  {
    q: 'What leaves my Mac?',
    a: 'Nothing you type or open. Each model downloads once from Hugging Face. The app sends no telemetry. This website counts two clicks, the Mac download and copying a model command, with no cookies and no ID.',
    link: { href: '/docs/security/#what-the-site-counts', label: 'What the site counts' },
  },
  {
    q: 'Is it free?',
    a: 'Yes. No trial, no paid tier, no ads. The code is Apache-2.0, so you can read it, change it and use it at work.',
  },
  {
    q: 'Do I need to be technical?',
    a: 'No. Download the app, pick a model it marks as a good fit, and press Start. There is a command line for developers, but you never have to open Terminal.',
  },
  {
    q: 'Which Mac do I need?',
    a: 'Any Mac with Apple silicon on macOS 26. 16 GB of memory is a good start. 8 GB runs the smaller models.',
    link: { href: '/models/fit/', label: 'Check your Mac' },
  },
  {
    q: 'Does it make my company compliant?',
    a: 'No app can do that by itself. What Noodle does: your prompts, files and replies stay on this Mac, and models run with no network connection. Whether that meets your rules is for your company to decide.',
  },
];
