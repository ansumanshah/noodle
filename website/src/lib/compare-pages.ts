import type { Product } from './site';

// Search landing pages ("X alternative", "do Y on a Mac"). Every number comes from the benchmarks page
// (content/docs/(reference)/benchmarks.mdx, public/data/*.json); every command from the docs.
// Each page says when the other tool is the better pick. Competitor numbers stay on /benchmarks.

export interface ComparePage {
  slug: string;
  product: Product['id'];
  /** <title>, written as the search people type. */
  title: string;
  description: string;
  eyebrow: string;
  h1: string;
  lede: string;
  points: { title: string; text: string }[];
  steps: { text: string; code?: string }[];
  /** Honest section: when the other tool is the better pick, or limits to know. */
  stay: { title: string; items: string[] };
  faq: { q: string; a: string }[];
}

const install = { text: 'Install Noodle. Apple silicon, macOS 26 or later.', code: 'brew install --cask ansumanshah/tap/noodle' };

export const comparePages: ComparePage[] = [
  {
    slug: 'docker-desktop-alternative',
    product: 'containers',
    title: 'Docker Desktop alternative for Mac',
    description: 'Noodle runs your docker, Compose and Buildx commands in one small Linux VM that sleeps when idle. docker run in 14.7 ms. Free and open source.',
    eyebrow: 'Docker Desktop alternative',
    h1: 'Keep your docker commands. Drop Docker Desktop.',
    lede: 'Same docker, Compose and Buildx commands. Noodle runs them in one small Linux VM that goes to sleep when you stop typing.',
    points: [
      { title: 'docker run in 14.7 ms', text: 'Docker Desktop took 124 ms on the same M4 Mac mini, with the same CPU and memory limits.' },
      { title: 'Ten containers in 232 MB', text: 'Docker Desktop needed 1,473 MB for the same ten. Median of three passes.' },
      { title: 'Zero wakeups when idle', text: 'Leave it running all day. With the VM asleep the daemon holds about 7 MB and never wakes the CPU.' },
      { title: 'No licence to buy', text: 'Apache-2.0. Use it at a company of any size. Docker Desktop needs a paid plan past a certain company size.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context next to Docker Desktop’s. Your current setup keeps working.', code: 'noodle setup --no-use' },
      { text: 'Copy your images across. Docker Desktop keeps its copy.', code: 'noodle import desktop-linux --images' },
      { text: 'Try it on one project. docker context use desktop-linux takes you back.', code: 'docker context use noodle' },
    ],
    stay: {
      title: 'When to keep Docker Desktop',
      items: [
        'You need Windows or Linux hosts. Noodle runs on Apple silicon Macs with macOS 26 or later.',
        'Your team uses Docker Desktop extensions, or IT manages Docker sign-in for you.',
        'I have tested import against isolated engines, not yet a real Docker Desktop install. Keep both until your images and volumes check out.',
      ],
    },
    faq: [
      { q: 'Does docker compose work?', a: 'Yes. Noodle speaks the Docker Engine API, so the docker CLI, Compose and Buildx work unchanged.' },
      { q: 'Do amd64 images run?', a: 'Yes, through Rosetta. An amd64 docker run took 18.4 ms.' },
      { q: 'Can I go back?', a: 'Yes. docker context use desktop-linux returns to Docker Desktop. Both stay installed.' },
    ],
  },
  {
    slug: 'orbstack-alternative',
    product: 'containers',
    title: 'Open-source OrbStack alternative',
    description: 'Docker containers, Linux machines and Kubernetes on your Mac, open source under Apache-2.0 and free at work. Engine cold start in 338 ms.',
    eyebrow: 'OrbStack alternative',
    h1: 'An OrbStack alternative you can read and build.',
    lede: 'Docker containers, Ubuntu and Alpine machines and a small Kubernetes cluster on your Mac. The app, the daemon and the guest agent are all on GitHub under Apache-2.0.',
    points: [
      { title: 'Up in 338 ms from cold', text: 'That is from nothing running to the first Docker reply. OrbStack took 2.5 s on the same Mac.' },
      { title: 'docker run in 14.7 ms', text: 'OrbStack took 169.5 ms in the same run, same CPU and memory limits.' },
      { title: 'Free at work too', text: 'No commercial licence. If something breaks, you can read the code that broke.' },
      { title: 'Plus local models and CI', text: 'The same app runs AI models and takes GitHub Actions jobs. Ignore those tabs if you only want containers.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context next to OrbStack’s.', code: 'noodle setup --no-use' },
      { text: 'Copy your images across. OrbStack keeps its copy.', code: 'noodle import orbstack --images' },
      { text: 'Switch one project over and see how it feels.', code: 'docker context use noodle' },
      { text: 'Need a Linux machine too?', code: 'noodle machine create dev --distro ubuntu' },
    ],
    stay: {
      title: 'When OrbStack is the better pick',
      items: [
        'OrbStack reads files from mounted folders faster, and creates small files faster. If your dev loop lives in a bind mount, measure both.',
        'OrbStack has run on far more Macs than Noodle has. You will hit edges it has already sanded off.',
        'I have tested import against isolated engines, not yet a real OrbStack install. Keep both until your data checks out.',
      ],
    },
    faq: [
      { q: 'Can I keep OrbStack installed?', a: 'Yes. Pick an engine per command with --context, or switch with docker context use.' },
      { q: 'Is there Kubernetes?', a: 'A single-node k3s cluster on the same engine: noodle kubernetes start.' },
      { q: 'Do .localhost names work?', a: 'Yes. Web containers answer at name.localhost without sudo or a hosts-file edit.' },
    ],
  },
  {
    slug: 'docker-on-mac',
    product: 'containers',
    title: 'Docker on Mac without Docker Desktop',
    description: 'Run docker, Compose and Buildx on an Apple silicon Mac without Docker Desktop. Noodle sets up the Docker CLI and runs containers in a small Linux VM.',
    eyebrow: 'Docker on a Mac',
    h1: 'Docker on your Mac, without Docker Desktop.',
    lede: 'Noodle sets up the real Docker CLI if you have none and runs one test container. Compose and Buildx download the first time you call them.',
    points: [
      { title: 'The real docker CLI', text: 'Setup reuses what you have. If you have nothing, it downloads the upstream CLI (19.6 MB) and checks it against a pinned checksum.' },
      { title: 'Wakes in 137 ms', text: 'The VM sleeps once you stop. Your next docker command wakes it before you notice.' },
      { title: 'amd64 images work', text: 'They run through Rosetta, so the x86-only image your team ships still starts.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle, choose Containers and follow setup. Or from a terminal:', code: 'noodle setup' },
      { text: 'Run your first container.', code: 'docker run --rm alpine echo hello' },
      { text: 'Start your project.', code: 'docker compose up' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'Noodle needs an Apple silicon Mac with macOS 26 or later.',
        'An image built only for another architecture will not start.',
      ],
    },
    faq: [
      { q: 'Do I need sudo?', a: 'No. Setup adds a Docker context and a LaunchAgent for your user.' },
      { q: 'How do I remove it?', a: 'noodle uninstall removes what Noodle set up and keeps your data. Add --delete-data --yes to delete that too.' },
    ],
  },
  {
    slug: 'ollama-alternative',
    product: 'models',
    title: 'Ollama alternative for Mac with chat and an API',
    description: 'Run GGUF and MLX models on your Mac in an app with chat, an OpenAI and Anthropic compatible API, and one-click Claude Code and Codex setup.',
    eyebrow: 'Ollama alternative',
    h1: 'Local models with a chat window and an API.',
    lede: 'Pick a model and press Run. It answers in a chat window and on a local URL your scripts can call.',
    points: [
      { title: 'First words in 312 ms', text: 'Long prompt, Qwen3 0.6B, the same GGUF file on both. Ollama took 328 ms.' },
      { title: 'GGUF and MLX', text: 'Pull from the catalog, or give it a Hugging Face repo.' },
      { title: 'Speaks OpenAI and Anthropic', text: 'Chat Completions, Responses, Anthropic Messages, embeddings and speech, all on one local URL with a key.' },
      { title: 'Claude Code on a local model', text: 'Models > Connections > Set Up writes one file of its own. It never touches your existing agent settings.' },
    ],
    steps: [
      install,
      { text: 'Run a model.', code: 'noodle model run qwen3.5-4b' },
      { text: 'Print the URL, model ID and key for your own apps.', code: 'noodle model endpoint' },
    ],
    stay: {
      title: 'When Ollama is the better pick',
      items: [
        'Ollama generated text about 1.3× faster in my run, and used about half the memory.',
        'Noodle does not serve Ollama’s own API (/api/chat, /api/tags). A tool that only speaks Ollama needs the OpenAI URL instead.',
        'Ollama runs on Windows and Linux. Noodle is for Apple silicon Macs.',
      ],
    },
    faq: [
      { q: 'Does it work offline?', a: 'Yes, after the model downloads. Chats run with Wi-Fi off.' },
      { q: 'Can other devices use my models?', a: 'Only if you turn it on with noodle model network on. Every request needs your key.' },
    ],
  },
  {
    slug: 'lm-studio-alternative',
    product: 'models',
    title: 'Open-source LM Studio alternative for Mac',
    description: 'An open-source Mac app for local AI models: chat, an OpenAI and Anthropic compatible API, and one-click Claude Code and Codex setup. Apache-2.0, no account.',
    eyebrow: 'LM Studio alternative',
    h1: 'Local models, in an app you can read.',
    lede: 'Chat with GGUF and MLX models and serve them to your own scripts and agents. No account, and the source is on GitHub under Apache-2.0.',
    points: [
      { title: 'Source on GitHub', text: 'The app, the server and the CLI. Build it yourself if you would rather not trust a download.' },
      { title: 'Control-Option-Space', text: 'Opens chat over whatever app you are in. Shortcuts and Spotlight work too.' },
      { title: 'Your agent, your model', text: 'One click points Claude Code or Codex at the model you have running.' },
      { title: 'Containers if you want them', text: 'Docker containers and GitHub Actions runners live in the same app. They stay off until you open them.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle, pick a model and press Run. Or from a terminal:', code: 'noodle model run qwen3.5-4b' },
      { text: 'Bring a model from Hugging Face.', code: 'noodle model pull hf.co/<org>/<repo>' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'I have not benchmarked LM Studio, so there are no speed claims against it here.',
        'LM Studio runs on Windows and Linux. Noodle is for Apple silicon Macs with macOS 26.',
      ],
    },
    faq: [
      { q: 'Does it need an account?', a: 'No. There is no sign-in and no telemetry.' },
      { q: 'Can I keep models on an external drive?', a: 'Yes: noodle model location /Volumes/Fast/models.' },
    ],
  },
  {
    slug: 'local-llm-mac',
    product: 'models',
    title: 'Run a local LLM on your Mac',
    description: 'Run AI models on an Apple silicon Mac, offline after the download. Chat in an app or call an OpenAI compatible API on localhost.',
    eyebrow: 'Local AI on a Mac',
    h1: 'Run an AI model on your Mac, offline.',
    lede: 'Download a model once. After that you can turn Wi-Fi off and keep chatting. Nothing you type leaves the Mac.',
    points: [
      { title: 'Paste the private stuff', text: 'Contracts, customer data, code you have not shipped. Prompts and replies stay on this machine.' },
      { title: 'Starts at 0.35 GB', text: 'The default chat model is 3.06 GB. Try a small one first if disk is tight.' },
      { title: 'Memory comes back', text: 'A model unloads after 30 seconds, 5 minutes or 1 hour idle. You pick.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle. It starts on Models. Pick one and press Run. Or:', code: 'noodle model run qwen3.5-4b' },
      { text: 'Call it from code with any OpenAI client.', code: 'noodle model endpoint' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'Needs an Apple silicon Mac with macOS 26 or later.',
        'Bigger models need more memory. If replies crawl, try a smaller one.',
      ],
    },
    faq: [
      { q: 'Which model should I start with?', a: 'The default chat model in the catalog, 3.06 GB. Smaller ones start at 0.35 GB.' },
      { q: 'Can I generate images or speech?', a: 'Yes. Images, speech and short videos are generated on your Mac.' },
    ],
  },
  {
    slug: 'github-actions-runner-mac',
    product: 'runners',
    title: 'Self-hosted GitHub Actions runner on Mac',
    description: 'Run GitHub Actions jobs on your own Mac with one line in your workflow. A fresh runner per job, Linux containers and native macOS with your Xcode.',
    eyebrow: 'GitHub Actions on your Mac',
    h1: 'Run your GitHub Actions jobs on your Mac.',
    lede: 'Change one line in a workflow and the job runs on your Mac, in a runner that is thrown away afterwards.',
    points: [
      { title: 'One line in your workflow', text: 'runs-on: [self-hosted, noodle]. That is the whole change.' },
      { title: 'A clean runner every job', text: 'GitHub’s own runner, pinned by version and checksum. Nothing leaks from one job into the next.' },
      { title: 'Your Xcode, natively', text: 'macOS jobs run on your Apple silicon, so Metal and on-device model tests work.' },
      { title: 'No minutes bill', text: 'Hosted macOS runners cost $0.062 a minute. The Mac on your desk is already paid for.' },
    ],
    steps: [
      install,
      { text: 'Connect a repo.', code: 'noodle runners add owner/repo' },
      { text: 'Point a Linux job at your Mac.', code: 'runs-on: [self-hosted, noodle]' },
      { text: 'Or a macOS job, pinned to an Xcode.', code: 'runs-on: [self-hosted, noodle-macos, xcode-26]' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'Public repos are off by default. A fork’s pull request could run code on your Mac, so they need --allow-public.',
        'macOS jobs run as you, in a fresh folder, without a sandbox. Use them for repos you trust.',
        'Jobs only run while your Mac is awake and Noodle is open. Close the lid and they wait.',
      ],
    },
    faq: [
      { q: 'How long does a runner stay warm?', a: 'One runner per repo waits 5 minutes after a job, so the next push skips registration.' },
      { q: 'Where do Linux jobs run?', a: 'In a fresh container per job on Noodle’s engine. Toolchains and caches stay per repo.' },
    ],
  },
];

export const comparePage = (slug: string) => comparePages.find((p) => p.slug === slug);
