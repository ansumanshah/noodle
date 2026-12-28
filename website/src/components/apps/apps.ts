// The four apps, in the order the page shows them. The Noodle, Tripod, Packet and Kite sites each
// carry this file, apps.css and the page. Change one, copy it to the other three.

export type AppId = 'noodle' | 'tripod' | 'packet' | 'kite'

export interface AppPicture {
  src: string
  width: number
  height: number
  alt: string
}

export interface App {
  id: AppId
  name: string
  /** Its site, once the app is released. Null until then, so nothing links to an unreleased app. */
  site: string | null
  status: string
  icon: string
  line: string
  text: string
  facts: string[]
  pictures: AppPicture[]
}

export const intro = {
  title: 'Four apps for people who build on a Mac.',
  text: 'I’m Ansuman Shah, and I make these in Bengaluru. Each one does its own job. None of them asks for an account.',
  description: 'Noodle, Tripod, Packet and Kite: four Mac apps by Ansuman Shah, one after the other.',
}

export const apps: App[] = [
  {
    id: 'noodle',
    name: 'Noodle',
    site: 'https://getnoodle.dev',
    status: 'Out now',
    icon: '/app-pictures/noodle.svg',
    line: 'AI models and containers, running on your own Mac.',
    text: 'Chat with a model with the Wi-Fi off. Run the Docker and Compose commands you already know. Give each GitHub Actions job a fresh runner on the machine under your desk.',
    facts: ['Free and open source', 'macOS 26, Apple silicon'],
    pictures: [
      {
        src: '/app-pictures/noodle-containers.webp',
        width: 1800,
        height: 1017,
        alt: 'Noodle listing the containers of a blog and a shop, with the details of the shop’s API container open beside them.',
      },
    ],
  },
  {
    id: 'tripod',
    name: 'Tripod',
    site: null,
    status: 'Not released yet',
    icon: '/app-pictures/tripod.webp',
    line: 'Every phone your app runs on, in one window.',
    text: 'Simulators, emulators and the real phones in your drawer, side by side. You touch them. Your coding agent drives the same screens and shows you each step it took.',
    facts: ['macOS 26.4, Apple silicon', 'Shows Packet’s requests beside the phone that made them'],
    pictures: [
      {
        src: '/app-pictures/tripod-wall.webp',
        width: 1720,
        height: 1856,
        alt: 'Tripod’s device wall with a Pixel 9, an iPhone 17e and an iPhone 18 Pro, all live.',
      },
    ],
  },
  {
    id: 'packet',
    name: 'Packet',
    site: null,
    status: 'Not released yet',
    icon: '/app-pictures/packet.svg',
    line: 'Find the request that failed, and send it again.',
    text: 'Packet sits inside your app and shows its network calls on the phone you’re testing. Packet Studio puts the same calls on your Mac, with room to read a response and replay it.',
    facts: ['React Native, web, iOS, Android and Node', 'Login headers are hidden as a request is captured'],
    pictures: [
      {
        src: '/app-pictures/packet-studio.webp',
        width: 1800,
        height: 1133,
        alt: 'Packet Studio with 24 requests from a shopping app, the failed ones marked, and the error a checkout request returned.',
      },
    ],
  },
  {
    id: 'kite',
    name: 'Kite',
    site: null,
    status: 'In private testing',
    icon: '/app-pictures/kite.svg',
    line: 'Say it, and your Mac does it.',
    text: 'Hold a key and talk. Kite opens, types, clicks and searches for you, at the desk or from your iPhone. Sending, deleting and paying always wait for your yes.',
    facts: ['macOS 26, Apple silicon', 'No Kite server between your phone and your Mac'],
    pictures: [
      {
        src: '/app-pictures/kite-ipad.webp',
        width: 900,
        height: 1306,
        alt: 'Kite on an iPad, connected to a Mac mini, with buttons for Display and Control.',
      },
      {
        src: '/app-pictures/kite-phone.webp',
        width: 720,
        height: 1565,
        alt: 'Kite on an iPhone, asking what the Mac should do.',
      },
    ],
  },
]

/** The other released apps and the page itself, for a site’s footer. */
export const footerLinks = (self: AppId) => [
  ...apps.flatMap((app) => (app.id !== self && app.site ? [{ label: app.name, href: app.site }] : [])),
  { label: 'All four apps', href: '/apps/' },
]
